import Foundation

/// Only a real connection-loss caller may label an archive as disconnected.
public enum PipelineTransportEndReason:String,Sendable {
    case transportUnconfirmed="transport_unconfirmed",connectionLost="disconnected"
    case deviceEndedWithoutStop="device_ended_without_stop",startUnconfirmed="start_unconfirmed"
    case tailUnconfirmed="tail_unconfirmed",interrupted="interrupted"
}

/// Local-only bridge from AudioReceiver's verifiedBytes to one continuous decoder.
/// Own this object until completion. Callbacks run on the serial I/O queue, outside
/// its admission lock; UI clients should dispatch their small updates to main.
/// Nothing starts a microphone, reconnects a device, or removes an archive.
public final class ContinuousRecordingPipeline: @unchecked Sendable {
    public enum Error: Swift.Error, Sendable, Equatable {
        case invalidState, invalidFrame, backpressure, decoder
    }
    public struct Progress: Sendable, Equatable {
        public let compressedBytes: Int64
        public let pcmBytes: Int64
        public let closedSegments: Int
        public let latestPCMURL: URL?
        public let missingFrames:Int64
        public let saturationFrames:Int64
        public init(compressedBytes:Int64,pcmBytes:Int64,closedSegments:Int,latestPCMURL:URL?,missingFrames:Int64=0,saturationFrames:Int64=0) {
            self.compressedBytes=compressedBytes;self.pcmBytes=pcmBytes;self.closedSegments=closedSegments
            self.latestPCMURL=latestPCMURL;self.missingFrames=missingFrames;self.saturationFrames=saturationFrames
        }
    }
    public struct Completion: Sendable {
        public let complete: Bool
        /// Fixed, non-sensitive codes shared with ContinuousArchive; never stderr.
        public let reason: String
        public let progress: Progress
        public let directory: URL
    }

    public let directory: URL
    private let io = DispatchQueue(label: "B01AKeeper.pipeline.io", qos: .utility)
    private let lock = NSLock()
    private let control = DispatchQueue(label:"B01AKeeper.pipeline.control",qos:.userInitiated)
    private let onFailure:(String)->Void
    private let archive: ContinuousArchive
    private var decoder: SirenTimelineDecoder!
    private var nextPCMFrame:Int64=0
    private let onProgress: (Progress) -> Void
    private let onComplete: (Completion) -> Void
    // Nil in production; deterministic admission/EOF scheduling regression test.
    var inputAdmissionHook: (() -> Void)?
    var ioAppendHook: (() -> Void)?
    // All state below except timer/report bookkeeping is protected by lock.
    private var started = false, accepting = false, finishRequested = false, terminal = false
    private var queuedRaw = 0, queuedPCM = 0
    private var expected: Int?
    private var hasAdmittedAudio = false, captureAnchorChanged = false
    private var transportComplete = false
    private var incompleteReason:PipelineTransportEndReason = .transportUnconfirmed
    private var failureReason: String?
    private var snapshot = Progress(compressedBytes: 0, pcmBytes: 0, closedSegments: 0, latestPCMURL: nil)
    // I/O-queue-only: a single coalesced report, never a history of callbacks/data.
    private var timer: DispatchSourceTimer?
    private var reported = Progress(compressedBytes: 0, pcmBytes: 0, closedSegments: 0, latestPCMURL: nil)
    private var lastReport = DispatchTime.now().uptimeNanoseconds

    public init(parent: URL, segmentSeconds: Int = 600,
                dailyFolders: Bool = false, archiveStartDate: Date = Date(),
                archiveCalendar: Calendar = Calendar.current,
                layout: ContinuousArchive.Layout? = nil,
                onFailure:@escaping(String)->Void = {_ in},
                onProgress: @escaping (Progress) -> Void,
                onComplete: @escaping (Completion) -> Void) throws {
        self.onProgress = onProgress; self.onComplete = onComplete;self.onFailure=onFailure
        // Even creation and initial journal writes belong exclusively to io.
        archive = try io.sync { try ContinuousArchive(parent: parent, segmentSeconds: segmentSeconds,
                                                     layout: layout ?? (dailyFolders ? .dailyFolders : .legacyFlat), archiveStartDate: archiveStartDate,
                                                     archiveCalendar: archiveCalendar) }
        directory = archive.directory
        decoder = try SirenTimelineDecoder(onFrame: { [weak self] data,index in
            self?.admitPCM(data,sourceFrame:index) ?? false
        },onGap:{[weak self] start,count in
            self?.admitGap(startFrame:start,count:count) ?? false
        },onSaturation:{[weak self] index in
            self?.admitSaturation(sourceFrame:index) ?? false
        }, onComplete: { [weak self] result in
            self?.decoderCompleted(result)
        })
    }

    /// Ordered with admission, even when the decoder is already started. This is
    /// metadata-only; it neither restarts the codec nor performs I/O under the lock.
    public func setCaptureStartDate(_ date: Date) throws {
        lock.lock(); defer { lock.unlock() }
        guard date.timeIntervalSince1970.isFinite, !captureAnchorChanged, !hasAdmittedAudio,
              !finishRequested, !terminal, failureReason == nil else { throw Error.invalidState }
        captureAnchorChanged = true
        io.async {
            do { try self.archive.setCaptureStartDate(date) }
            catch { self.stop(self.archiveReason(error)) }
        }
    }

    /// Updated after every archive operation, independently of callback throttling.
    public var progress: Progress {
        lock.lock(); defer { lock.unlock() }; return snapshot
    }

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !started, !finishRequested, !terminal, failureReason == nil else { throw Error.invalidState }
        started = true
        do { try decoder.start() }
        catch {
            // Explicit pre-launch exception: decoder.start only throws before a
            // successful Process.run (fcntl/run failure); no reader/PCM callback
            // exists and that decoder cannot emit onComplete. Seal the empty,
            // incomplete archive on io; never synthesize successful decode/EOF.
            recordFailureLocked("decode_error")
            io.async { self.finalize(.failure(.launch)) }
            throw Error.decoder
        }
        accepting = true
        io.async { self.startReporting() }
    }

    /// Atomic bounded admission. Rejected data is never queued or archived.
    /// An exhausted budget is terminal (transport must not silently lose a chunk).
    public func appendVerified(_ bytes: [UInt8]) throws {
        guard !bytes.isEmpty, bytes.count % 40 == 0 else { throw Error.invalidFrame }
        lock.lock(); defer { lock.unlock() }
        guard started, accepting, !terminal, failureReason == nil else { throw Error.invalidState }
        // Include decoder input still awaiting its pipe writer in the same budget.
        guard bytes.count <= 65_536 - queuedRaw - decoder.queuedInputBytes else {
            stopLocked("interrupted"); throw Error.backpressure
        }
        hasAdmittedAudio = true
        queuedRaw += bytes.count
        inputAdmissionHook?()
        // Enqueue under the SAME lock as finish: an admitted tail cannot follow EOF.
        io.async {
            defer { self.lock.lock(); self.queuedRaw -= bytes.count; self.lock.unlock() }
            do {
                self.ioAppendHook?()
                try self.archive.appendCompressed(bytes)
                // Raw file writes must precede decoder admission, never vice versa.
                self.lock.lock(); let decode = self.failureReason == nil; self.lock.unlock()
                if decode { try self.decoder.append(bytes) }
            } catch {
                self.stop(self.archiveReason(error))
            }
            self.updateProgress()
        }
    }

    /// Graceful FIFO EOF: already admitted input and resulting PCM are not cancelled.
    public func finish(expectedCompressedBytes: Int?, transportComplete: Bool,incompleteReason:PipelineTransportEndReason = .transportUnconfirmed) {
        lock.lock(); defer { lock.unlock() }
        guard !finishRequested, !terminal else { return }
        finishRequested = true; accepting = false
        expected = expectedCompressedBytes; self.transportComplete = transportComplete;self.incompleteReason=incompleteReason
        if !started {
            stopLocked("interrupted")
        } else {
            io.async { self.decoder.finish() }
        }
    }

    /// Invalidate admission immediately; unlike finish this aborts the decoder.
    /// Already queued archive writes are retained as an explicitly incomplete prefix.
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard !terminal else { return }
        stopLocked("cancelled")
    }

    // Called under admission lock; delivery is immediate asynchronous control work,
    // never disk I/O or a callback under this lock. Explicit cancellation is not an error notice.
    private func recordFailureLocked(_ reason:String) {
        guard failureReason==nil else{return}
        failureReason=reason
        if reason != "cancelled" {control.async{[weak self] in self?.onFailure(reason)}}
    }
    private func stopLocked(_ reason: String) {
        recordFailureLocked(reason)
        accepting = false
        decoder.cancel()
    }
    private func stop(_ reason: String) {
        lock.lock(); defer { lock.unlock() }
        guard !terminal else { return }; stopLocked(reason)
    }
    private func archiveReason(_ error: Swift.Error) -> String {
        if error is SirenStreamDecoder.Failure { return "decode_error" }
        if let archiveError = error as? ContinuousArchive.Error,
           archiveError == .insufficientSpace || archiveError == .capacityUnavailable { return "disk_space" }
        return "io_error"
    }

    /// Called on decoder state queue: only accounting + bounded asynchronous enqueue.
    /// In particular no disk writes, io.sync, condition waits or user callbacks here.
    private func admitPCM(_ data: Data,sourceFrame:Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !terminal else { return false }
        guard data.count==640,sourceFrame==nextPCMFrame,nextPCMFrame<Int64.max else {
            recordFailureLocked("decode_error");accepting=false;return false
        }
        guard data.count <= 1_048_576 - queuedPCM else {
            recordFailureLocked("interrupted")
            accepting = false
            // Returning false makes the decoder stop itself without reentrancy.
            return false
        }
        nextPCMFrame+=1
        queuedPCM += data.count
        io.async {
            defer { self.lock.lock(); self.queuedPCM -= data.count; self.lock.unlock() }
            do { try self.archive.appendPCM(data) }
            catch { self.stop(self.archiveReason(error)) }
            self.updateProgress()
        }
        return true
    }

    private func admitSaturation(sourceFrame:Int64)->Bool {
        lock.lock();defer{lock.unlock()}
        guard !terminal,sourceFrame>=0,sourceFrame==nextPCMFrame-1 else{return false}
        // Ordered directly after its PCM task; bounded by the same PCM admission budget.
        io.async {
            do{try self.archive.noteValidSaturation(sourceFrame:sourceFrame)}
            catch{self.stop(self.archiveReason(error))}
            self.updateProgress()
        }
        return true
    }

    private func admitGap(startFrame:Int64,count:Int64)->Bool {
        lock.lock();defer{lock.unlock()}
        guard !terminal else{return false}
        guard count>0,count<=3,startFrame==nextPCMFrame,count<=Int64.max-nextPCMFrame else {
            recordFailureLocked("decode_error");accepting=false;return false
        }
        let cost=Int(count)*640
        guard cost<=1_048_576-queuedPCM else{recordFailureLocked("interrupted");accepting=false;return false}
        nextPCMFrame+=count;queuedPCM+=cost
        io.async {
            defer{self.lock.lock();self.queuedPCM-=cost;self.lock.unlock()}
            do{try self.archive.skipPCMFrames(startFrame:startFrame,count:count)}
            catch{self.stop(self.archiveReason(error))}
            self.updateProgress()
        }
        return true
    }

    private func decoderCompleted(_ result: Result<SirenTimelineDecoder.Statistics, SirenStreamDecoder.Failure>) {
        lock.lock(); defer { lock.unlock() }
        if case .failure = result,!isExpectedEmptyStartFailure(result) {recordFailureLocked("decode_error")}
        accepting = false
        // Decoder guarantees every PCM callback has returned: all accepted PCM tasks
        // are now before this final task on this very same queue.
        io.async { self.finalize(result) }
    }

    // Called under lock. An explicitly failed start with no admitted compressed
    // input cannot substantiate a codec failure; actual data failures retain priority.
    private func isExpectedEmptyStartFailure(_ result:Result<SirenTimelineDecoder.Statistics,SirenStreamDecoder.Failure>)->Bool {
        guard finishRequested,!transportComplete,!hasAdmittedAudio,incompleteReason == .startUnconfirmed else{return false}
        if case .failure(.sampleCount)=result{return true};return false
    }
    private func finalize(_ result: Result<SirenTimelineDecoder.Statistics, SirenStreamDecoder.Failure>) {
        lock.lock()
        guard !terminal else { lock.unlock(); return }
        terminal = true; accepting = false
        var reason = failureReason
        if reason == nil {
            switch result {
            case .failure: reason = isExpectedEmptyStartFailure(result) ? incompleteReason.rawValue : "decode_error"
            case .success(let stats):
                if !finishRequested || !transportComplete { reason = incompleteReason.rawValue }
                else if let expected, expected > 0,
                        Int64(expected) == archive.totalCompressedBytes,
                        Int64(stats.compressedBytes) == archive.totalCompressedBytes,
                        Int64(stats.pcmBytes) == archive.totalPCMBytes,
                        Int64(stats.missingFrames) == archive.missingPCMFrames,
                        Int64(stats.saturationFrames) == archive.validSaturationFrames,
                        archive.totalCompressedBytes <= Int64.max / 16,
                        archive.totalCompressedBytes * 16 == archive.pcmTimelineBytes {
                    // Success certifies exact PCM timestamps plus recorded gaps; unknown diagnostics remain fatal.
                } else { reason = "interrupted" }
            }
        }
        lock.unlock()
        var complete = reason == nil
        do { try archive.finish(complete: complete, reason: reason ?? "finished") }
        catch { complete = false; reason = archiveReason(error) }
        if complete,archive.missingPCMFrames>0 {complete=false;reason="audio_gaps"}
        timer?.cancel(); timer = nil
        updateProgress(report: false)
        publish(force: true)
        onComplete(Completion(complete: complete, reason: reason ?? "finished", progress: progress, directory: directory))
    }

    private func startReporting() {
        let source = DispatchSource.makeTimerSource(queue: io)
        source.schedule(deadline: .now() + 1, repeating: 1)
        source.setEventHandler { [weak self] in self?.publish(force: false) }
        timer = source; source.resume()
    }
    private func updateProgress(report: Bool = true) {
        let value = Progress(compressedBytes: archive.totalCompressedBytes, pcmBytes: archive.totalPCMBytes,
                             closedSegments: archive.closedPCMCount, latestPCMURL: archive.latestPCMURL,missingFrames:archive.missingPCMFrames,saturationFrames:archive.validSaturationFrames)
        lock.lock(); let closed = value.closedSegments != snapshot.closedSegments || value.missingFrames != snapshot.missingFrames; snapshot = value; lock.unlock()
        if report { publish(force: closed) }
    }
    private func publish(force: Bool) {
        let value = progress, now = DispatchTime.now().uptimeNanoseconds
        guard force || (value != reported && now - lastReport >= 1_000_000_000) else { return }
        reported = value; lastReport = now
        onProgress(value)
    }
    deinit { timer?.cancel(); decoder?.cancel() }
}
