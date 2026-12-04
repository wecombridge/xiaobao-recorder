import Foundation
import Darwin

/// One bundled local decoder preserves codec state and original source-frame PTS.
/// All callbacks are ordered on one serial queue and must admit only bounded downstream work.
public final class SirenTimelineDecoder:@unchecked Sendable {
    public typealias Failure = SirenStreamDecoder.Failure
    public struct Statistics:Sendable,Equatable {
        public let compressedBytes:Int
        public let pcmBytes:Int
        public let missingFrames:Int
        public let saturationFrames:Int
        public init(compressedBytes:Int,pcmBytes:Int,missingFrames:Int,saturationFrames:Int=0) {
            self.compressedBytes=compressedBytes;self.pcmBytes=pcmBytes;self.missingFrames=missingFrames;self.saturationFrames=saturationFrames
        }
    }
    private let process=Process(),stdinPipe=Pipe(),stdoutPipe=Pipe(),stderrPipe=Pipe()
    private let inputQueue=DispatchQueue(label:"B01AKeeper.timeline.input")
    private let stateQueue=DispatchQueue(label:"B01AKeeper.timeline.state")
    private let outputQueue=DispatchQueue(label:"B01AKeeper.timeline.output",qos:.userInitiated)
    private let errorQueue=DispatchQueue(label:"B01AKeeper.timeline.errors")
    private let lock=NSLock()
    private let binary:URL
    private let inputLimit:Int
    private let outputLimit=1_048_576
    private let onFrame:(Data,Int64)->Bool
    private let onGap:(Int64,Int64)->Bool
    private let onSaturation:(Int64)->Bool
    private let onComplete:(Result<Statistics,Failure>)->Void
    // Nil in production; permits deterministic scheduling tests without replacing the executable.
    var inputAdmissionHook:(()->Void)?
    // Protected by lock; never retain unbounded audio or stderr.
    private var started=false,accepting=false,finishing=false,completed=false
    private var inputPending=0,outputPending=0,acceptedBytes=0
    private var firstFailure:Failure?
    // Confined to stateQueue.
    private var outputEOF=false,errorEOF=false,inputClosed=false
    private var exitStatus:Int32?
    private var pcmBytes=0
    private var pcmBuffer=Data()
    private var descriptors=[(index:Int64,checksum:UInt32,saturated:Bool)]()
    private var metadata:SirenTimelineMetadata
    private var saturationIndex:Int64?
    private var saturationFrames=0
    private var recognizedBadPackets=0,missingFrames=0,badSinceMetadataFrame=0
    // At most one source gap may wait for interleaved stderr diagnostic evidence.
    private var pendingGapDeadline:DispatchWorkItem?
    private var gapDeadlineGeneration=0
    private var unresolvedBadDeadline:DispatchWorkItem?
    private var unresolvedBadGeneration=0
    private var nextFrame:Int64=0
    private var recentMissing=[Int64]()

    static func helperURL(bundle:URL,package:URL)->URL? {
        if bundle.pathExtension=="app" {return bundle.appendingPathComponent("Contents/Helpers/B01ASirenDecoder")}
#if DEBUG
        return package.appendingPathComponent(".build/native/B01ASirenDecoder")
#else
        return nil
#endif
    }
    public convenience init(maxQueuedInputBytes:Int=65_536,onFrame:@escaping(Data,Int64)->Bool,onGap:@escaping(Int64,Int64)->Bool,onSaturation:@escaping(Int64)->Bool={_ in true},onComplete:@escaping(Result<Statistics,Failure>)->Void) throws {
        let package=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let helper=Self.helperURL(bundle:Bundle.main.bundleURL,package:package),FileManager.default.isExecutableFile(atPath:helper.path) else{throw Failure.unavailable}
        try self.init(executableURL:helper,maxQueuedInputBytes:maxQueuedInputBytes,requireNative:true,onFrame:onFrame,onGap:onGap,onSaturation:onSaturation,onComplete:onComplete)
    }
    // Executable injection is internal and only used by malformed-child/EOF tests.
    init(executableURL:URL,maxQueuedInputBytes:Int=65_536,requireNative:Bool=false,onFrame:@escaping(Data,Int64)->Bool,onGap:@escaping(Int64,Int64)->Bool,onSaturation:@escaping(Int64)->Bool={_ in true},onComplete:@escaping(Result<Statistics,Failure>)->Void) throws {
        guard maxQueuedInputBytes>=40,maxQueuedInputBytes<=65_536 else{throw Failure.invalidState}
        binary=executableURL;inputLimit=maxQueuedInputBytes;metadata=SirenTimelineMetadata(requireNative:requireNative)
        self.onFrame=onFrame;self.onGap=onGap;self.onSaturation=onSaturation;self.onComplete=onComplete
    }
    /// Cancellation handle for the legacy bounded export adapter; never a foreign process.
    public var runningProcess:Process? {lock.lock();defer{lock.unlock()};return started && !completed ? process:nil}
    public var queuedInputBytes:Int {lock.lock();defer{lock.unlock()};return inputPending}
    public var queuedOutputBytes:Int {lock.lock();defer{lock.unlock()};return outputPending}
    private var fault:Failure? {lock.lock();defer{lock.unlock()};return firstFailure}

    public func start() throws {
        let header=Data("B01ASIRN1\n".utf8)
        lock.lock()
        guard !started,!completed,firstFailure==nil else{lock.unlock();throw Failure.invalidState}
        started=true
        // Linearize launch/header admission with append/cancel; no audio can precede the header.
        process.executableURL=binary
        process.arguments=["--stream"]
        process.environment=["LC_ALL":"C","LANG":"C","PATH":"/usr/bin:/bin"]
        process.standardInput=stdinPipe;process.standardOutput=stdoutPipe;process.standardError=stderrPipe
        // Per-FD suppression, not a process-wide SIGPIPE handler.
        guard fcntl(stdinPipe.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{
            accepting=false;firstFailure = .launch;lock.unlock();throw Failure.launch
        }
        process.terminationHandler={ [weak self] p in
            guard let s=self else{return}
            s.stateQueue.async{[weak s] in
                guard let s=s else{return};s.exitStatus=p.terminationStatus
                s.lock.lock();let ending=s.finishing || s.firstFailure != nil;s.lock.unlock()
                if !ending{s.fail(.process)}
                s.checkCompletion()
            }
        }
        do {try process.run()} catch {
            accepting=false;firstFailure = .launch;lock.unlock();throw Failure.launch
        }
        startReader(stdoutPipe.fileHandleForReading,errors:false)
        startReader(stderrPipe.fileHandleForReading,errors:true)
        inputQueue.async{[weak self] in
            guard let s=self,s.fault==nil else{return}
            do {try s.stdinPipe.fileHandleForWriting.write(contentsOf:header)}catch{s.fail(.process)}
        }
        accepting=true;lock.unlock()
    }
    public func append(_ compressed:[UInt8]) throws {
        guard !compressed.isEmpty,compressed.count%40==0 else{throw Failure.invalidFrame}
        lock.lock()
        guard started,accepting,!completed,firstFailure==nil else{lock.unlock();throw Failure.invalidState}
        guard compressed.count<=inputLimit-inputPending,
              compressed.count<=Int.max/16-acceptedBytes else{lock.unlock();throw Failure.backpressure}
        inputPending+=compressed.count;acceptedBytes+=compressed.count
        inputAdmissionHook?()
        let data=Data(compressed)
        // Admission and queue order share the lock with finish/cancel. No accepted tail can follow EOF.
        inputQueue.async{[weak self] in
            guard let s=self else{return}
            defer{s.lock.lock();s.inputPending-=data.count;s.lock.unlock()}
            guard s.fault==nil else{return}
            do {
                try s.stdinPipe.fileHandleForWriting.write(contentsOf:data)
            }catch{s.fail(.process)}
        }
        lock.unlock()
    }
    public func finish() {
        lock.lock()
        guard started else{lock.unlock();fail(.invalidState);return}
        guard !finishing,!completed,firstFailure==nil else{lock.unlock();return}
        finishing=true;accepting=false
        closeInputAfterQueuedFrames()
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline:.now()+10){[weak self] in
            guard let s=self else{return}
            s.lock.lock();let waiting = !s.completed;s.lock.unlock()
            if waiting{s.fail(.timeout)}
        }
    }
    public func cancel() {fail(.cancelled)}

    private func closeInputAfterQueuedFrames() {
        inputQueue.async{[weak self] in
            guard let s=self else{return}
            try? s.stdinPipe.fileHandleForWriting.close()
            s.stateQueue.async{[weak s] in s?.inputClosed=true;s?.checkCompletion()}
        }
    }
    private func fail(_ failure:Failure) {
        lock.lock()
        guard !completed,firstFailure==nil else{lock.unlock();return}
        firstFailure=failure;accepting=false
        let wasStarted=started;lock.unlock()
        stateQueue.async{[weak self] in self?.clearGapDeadline();self?.clearUnresolvedBadDeadline()}
        if !wasStarted {
            stateQueue.async{[weak self] in
                guard let s=self else{return}
                s.outputEOF=true;s.errorEOF=true;s.inputClosed=true;s.exitStatus = -1;s.checkCompletion()
            }
            return
        }
        closeInputAfterQueuedFrames()
        if process.isRunning{process.terminate()}
        let child=process
        DispatchQueue.global().asyncAfter(deadline:.now()+2){if child.isRunning{_ = Darwin.kill(child.processIdentifier,SIGKILL)}}
    }
    private func startReader(_ handle:FileHandle,errors:Bool) {
        let queue=errors ? errorQueue : outputQueue
        queue.async{[weak self,handle] in
            let fd=handle.fileDescriptor
            var buffer=Array(repeating:UInt8(0),count:32_768)
            while true {
                let count=Darwin.read(fd,&buffer,buffer.count)
                if count>0 {
                    let data=Data(buffer.prefix(count))
                    if errors{self?.receiveDiagnostics(data)}else{self?.admitPCM(data)}
                }else if count==0 {
                    self?.readerEnded(errors:errors);return
                }else if errno != EINTR {
                    self?.fail(.readFailure);self?.readerEnded(errors:errors);return
                }
            }
        }
    }
    private func receiveDiagnostics(_ data:Data) {
        // Synchronize the producer: stderr cannot enqueue an unbounded number of chunks/descriptors.
        stateQueue.sync {
            guard fault==nil else{return}
            do {
                try metadata.consume(data) {event in
                    switch event {
                    case let .saturation(index):
                        lock.lock();let accepted=Int64(acceptedBytes/40);lock.unlock()
                        guard saturationIndex==nil,index<accepted else{throw Failure.sampleCount}
                        saturationIndex=index
                    case .badPacket:
                        lock.lock();let accepted=acceptedBytes/40;lock.unlock()
                        guard recognizedBadPackets<accepted else{throw Failure.sampleCount}
                        recognizedBadPackets+=1;badSinceMetadataFrame+=1
                        // Do not wait for PCM, another descriptor, or caller EOF to stop a bad run.
                        guard badSinceMetadataFrame<=3 else{throw Failure.sampleCount}
                        refreshUnresolvedBadDeadline()
                    case let .frame(index,checksum):
                        badSinceMetadataFrame=0
                        lock.lock();let accepted=Int64(acceptedBytes/40);lock.unlock()
                        guard index<accepted else{throw Failure.sampleCount}
                        guard descriptors.count<2048 else{throw Failure.backpressure}
                        descriptors.append((index,checksum,saturationIndex==index));saturationIndex=nil
                    }
                }
                drainFrames()
            }catch let failure as Failure {fail(failure)}catch{fail(.diagnostic)}
        }
    }
    private func admitPCM(_ data:Data) {
        lock.lock()
        guard firstFailure==nil,!completed else{lock.unlock();return}
        guard data.count<=outputLimit-outputPending else{lock.unlock();fail(.backpressure);return}
        outputPending+=data.count;lock.unlock()
        stateQueue.async{[weak self] in
            guard let s=self else{return}
            guard s.fault==nil else{s.releasePCM(data.count);return}
            s.pcmBuffer.append(data);s.drainFrames()
        }
    }
    private func releasePCM(_ count:Int) {lock.lock();outputPending-=count;lock.unlock()}
    private func clearUnresolvedBadDeadline() {
        unresolvedBadDeadline?.cancel();unresolvedBadDeadline=nil;unresolvedBadGeneration+=1
    }
    private func refreshUnresolvedBadDeadline() {
        // An old delayed descriptor is not proof that a recent run of packet failures ended.
        // Allow transient cross-FD backlog, but never keep >3 unpaired rejections indefinitely.
        guard fault==nil,recognizedBadPackets-missingFrames>3 else {
            if unresolvedBadDeadline != nil {clearUnresolvedBadDeadline()}
            return
        }
        guard unresolvedBadDeadline==nil else{return}
        unresolvedBadGeneration+=1
        let generation=unresolvedBadGeneration
        let deadline=DispatchWorkItem{[weak self] in
            guard let s=self,s.unresolvedBadGeneration==generation,s.fault==nil else{return}
            s.unresolvedBadDeadline=nil
            if s.recognizedBadPackets-s.missingFrames>3 {s.fail(.sampleCount)}
        }
        unresolvedBadDeadline=deadline
        stateQueue.asyncAfter(deadline:.now()+1,execute:deadline)
    }
    private func clearGapDeadline() {
        pendingGapDeadline?.cancel();pendingGapDeadline=nil;gapDeadlineGeneration+=1
    }
    private func gapHasEvidence(count:Int64)->Bool {
        guard Int64(recognizedBadPackets-missingFrames)>=count else {
            // Known log context and its message can straddle a framecrc write. Hold both FIFOs
            // unchanged until the exact rejection arrives; never release an inferred gap first.
            if errorEOF {fail(.diagnostic);return false}
            if pendingGapDeadline==nil {
                gapDeadlineGeneration+=1
                let generation=gapDeadlineGeneration
                let deadline=DispatchWorkItem{[weak self] in
                    guard let s=self,s.gapDeadlineGeneration==generation,s.fault==nil else{return}
                    s.pendingGapDeadline=nil;s.fail(.diagnostic)
                }
                pendingGapDeadline=deadline
                stateQueue.asyncAfter(deadline:.now()+1,execute:deadline)
            }
            return false
        }
        if pendingGapDeadline != nil {clearGapDeadline()}
        return true
    }
    private func emitGap(until end:Int64)->Bool {
        let count=end-nextFrame
        guard count>0 else{return true}
        guard count<=3 else{fail(.sampleCount);return false}
        guard gapHasEvidence(count:count) else{return false}
        for index in nextFrame..<end {
            recentMissing.removeAll{$0<=index-1500}
            guard recentMissing.count<10 else{fail(.sampleCount);return false}
            recentMissing.append(index)
        }
        guard onGap(nextFrame,count) else{fail(.backpressure);return false}
        missingFrames+=Int(count);nextFrame=end;return fault==nil
    }
    private func drainFrames() {
        defer{refreshUnresolvedBadDeadline()}
        while fault==nil,!descriptors.isEmpty,pcmBuffer.count>=640 {
            let descriptor=descriptors[0],index=descriptor.index
            guard index>=nextFrame else{fail(.sampleCount);return}
            let frame=Data(pcmBuffer.prefix(640))
            var s1:UInt32=0,s2:UInt32=0
            for byte in frame {s1=(s1+UInt32(byte))%65521;s2=(s2+s1)%65521}
            guard (s2 << 16 | s1)==descriptor.checksum else{fail(.sampleCount);return}
            guard emitGap(until:index),fault==nil else{return}
            descriptors.removeFirst();pcmBuffer.removeFirst(640)
            guard onFrame(frame,index) else{releasePCM(640);fail(.backpressure);return}
            releasePCM(640);pcmBytes+=640;nextFrame=index+1
            if descriptor.saturated {
                guard onSaturation(index) else{fail(.backpressure);return}
                saturationFrames+=1
            }
        }
    }
    private func readerEnded(errors:Bool) {
        stateQueue.async{[weak self] in
            guard let s=self else{return}
            if errors{
                if s.fault==nil {
                    do{try s.metadata.finish()}catch let failure as Failure{s.fail(failure)}catch{s.fail(.diagnostic)}
                }
                s.errorEOF=true;s.drainFrames()
            }else{s.outputEOF=true}
            s.checkCompletion()
        }
    }
    private func checkCompletion() {
        guard outputEOF,errorEOF,inputClosed,let status=exitStatus else{return}
        lock.lock();let alreadyCompleted=completed;lock.unlock()
        guard !alreadyCompleted else{return}
        lock.lock();let accepted=acceptedBytes,finishingNormally=finishing;lock.unlock()
        if fault==nil && (!finishingNormally || status != 0){fail(.process)}
        if fault==nil {
            drainFrames()
            guard fault==nil else{checkCompletion();return}
            if !pcmBuffer.isEmpty || !descriptors.isEmpty || accepted==0 {fail(.sampleCount)}
            else {_ = emitGap(until:Int64(accepted/40))}
        }
        if fault==nil && (missingFrames != recognizedBadPackets || pcmBytes+missingFrames*640 != accepted/40*640) {fail(.sampleCount)}
        lock.lock()
        guard !completed else{lock.unlock();return}
        completed=true;accepting=false;outputPending=0
        let error=firstFailure;lock.unlock()
        clearGapDeadline();clearUnresolvedBadDeadline();pcmBuffer.removeAll();descriptors.removeAll()
        if let error=error{onComplete(.failure(error))}
        else{onComplete(.success(.init(compressedBytes:accepted,pcmBytes:pcmBytes,missingFrames:missingFrames,saturationFrames:saturationFrames)))}
    }
    deinit {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning{
            process.terminate()
            let child=process
            DispatchQueue.global().asyncAfter(deadline:.now()+2){if child.isRunning{_ = Darwin.kill(child.processIdentifier,SIGKILL)}}
        }
    }
}
