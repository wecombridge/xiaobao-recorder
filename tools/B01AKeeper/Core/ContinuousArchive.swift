import Foundation
import Darwin

/// Synchronous, local-only writer. The caller must exclusively use one serial queue.
/// Inputs are already-confirmed, ordered prefixes; no decoding or tail verification is performed here.
public final class ContinuousArchive {
    public enum Error: Swift.Error, Equatable {
        case invalidConfiguration, unalignedCompressed, unalignedPCM, closed, failed
        case insufficientSpace, capacityUnavailable, io, unsafePath, alreadyExists, inconsistentStreams
    }

    public enum Layout: String, Sendable {
        /// Safe production layout: choose the start-day container once; never rotate directories.
        case fixedSession
        /// Historical civil-day routing; retained for old callers and regression tests.
        case dailyFolders
        /// Historical flat-parent behavior, including canonicalizing the supplied parent.
        case legacyFlat
    }
    public let layout: Layout
    public let directory: URL
    public private(set) var totalCompressedBytes: Int64 = 0
    public private(set) var totalPCMBytes: Int64 = 0
    /// Original PCM clock, including explicitly journaled missing codec frames.
    public private(set) var pcmTimelineBytes: Int64 = 0
    public private(set) var missingPCMFrames: Int64 = 0
    public private(set) var validSaturationFrames:Int64=0
    private var lastSaturationFrame:Int64 = -1
    private var pcmSourceStartBytes: Int64 = 0
    public private(set) var closedPCMCount = 0
    public private(set) var latestPCMURL: URL?

    private final class OwnedFile {
        var fd: Int32
        let name: String
        let directory: RecordingFolders.DirectoryHandle
        let device: dev_t
        let inode: ino_t
        var bytes = 0
        var damaged = false
        init(fd: Int32, name: String, info: stat, directory: RecordingFolders.DirectoryHandle) {
            self.fd = fd; self.name = name; self.directory = directory; device = info.st_dev; inode = info.st_ino
        }
        deinit { if fd >= 0 { Darwin.close(fd) } }
    }
    private let directoryHandle: RecordingFolders.DirectoryHandle
    private let rootHandle: RecordingFolders.DirectoryHandle
    private let sessionName: String
    private let dailyFolders: Bool
    private var captureStartDate: Date
    private let archiveCalendar: Calendar
    private var captureAnchorChanged = false
    private let compressedLimit: Int
    private let pcmLimit: Int
    private let reserveBytes: Int64
    private let spaceAvailable: () throws -> Int64
    private var compressed: OwnedFile?
    private var pcm: OwnedFile?
    private var journal: OwnedFile?
    private var compressedCount = 0
    private var ended = false
    private var hadFailure = false

    public convenience init(parent: URL, segmentSeconds: Int = 600,
                dailyFolders: Bool = false, archiveStartDate: Date = Date(),
                archiveCalendar: Calendar = Calendar.current,
                reserveBytes: Int64 = 64 * 1024 * 1024,
                spaceAvailable: (() throws -> Int64)? = nil) throws {
        try self.init(parent: parent, segmentSeconds: segmentSeconds,
                      layout: dailyFolders ? .dailyFolders : .legacyFlat,
                      archiveStartDate: archiveStartDate, archiveCalendar: archiveCalendar,
                      reserveBytes: reserveBytes, spaceAvailable: spaceAvailable)
    }

    public init(parent: URL, segmentSeconds: Int = 600, layout: Layout,
                archiveStartDate: Date = Date(), archiveCalendar: Calendar = Calendar.current,
                reserveBytes: Int64 = 64 * 1024 * 1024,
                spaceAvailable: (() throws -> Int64)? = nil) throws {
        let dailyFolders = layout == .dailyFolders
        self.layout = layout
        // Classic RIFF has a UInt32 size, including its 36-byte overhead.
        guard parent.isFileURL, archiveStartDate.timeIntervalSince1970.isFinite, segmentSeconds > 0,
              (layout == .legacyFlat || segmentSeconds <= 600),
              segmentSeconds <= Int((UInt32.max - 36) / 32000), reserveBytes >= 0 else {
            throw Error.invalidConfiguration
        }
        compressedLimit = segmentSeconds * 2000
        pcmLimit = segmentSeconds * 32000
        self.reserveBytes = reserveBytes
        self.dailyFolders = dailyFolders
        self.captureStartDate = archiveStartDate
        var frozenCalendar=archiveCalendar
        frozenCalendar.timeZone=TimeZone(identifier:archiveCalendar.timeZone.identifier) ?? archiveCalendar.timeZone
        self.archiveCalendar = frozenCalendar
        // Legacy callers retain their historical canonical-parent behavior.
        let base = layout == .legacyFlat ? parent.standardizedFileURL.resolvingSymlinksInPath() : parent.standardizedFileURL
        rootHandle = try RecordingFolders.openDirectory(base)
        sessionName = "session-" + UUID().uuidString.lowercased()
        let container: RecordingFolders.DirectoryHandle
        if layout != .legacyFlat {
            let day = RecordingFolders.dayURL(root: base, date: archiveStartDate, calendar: archiveCalendar).lastPathComponent
            container = try RecordingFolders.child(rootHandle, name: day, existing: true)
        } else { container = rootHandle }
        directoryHandle = try RecordingFolders.child(container, name: sessionName, existing: false)
        directory = directoryHandle.url
        let sessionURL = directory
        self.spaceAvailable = spaceAvailable ?? {
            do {
                let attrs = try FileManager.default.attributesOfFileSystem(forPath: sessionURL.path)
                guard let bytes = attrs[.systemFreeSize] as? NSNumber else { throw Error.capacityUnavailable }
                return bytes.int64Value
            } catch { throw Error.capacityUnavailable }
        }
        try checkSpace(1024)
        journal = try create("events.jsonl", appendOnly: true)
        try event("started")
        if dailyFolders { try recordDirectory(directoryHandle) }
    }

    /// Set the actual transport capture epoch once, before either stream has audio.
    /// Journal placement remains the bootstrap directory; audio follows this epoch.
    public func setCaptureStartDate(_ date: Date) throws {
        try ensureOpen()
        guard date.timeIntervalSince1970.isFinite, !captureAnchorChanged,
              totalCompressedBytes == 0, pcmTimelineBytes == 0 else { throw Error.invalidConfiguration }
        captureStartDate = date; captureAnchorChanged = true
    }

    public func appendCompressed(_ bytes: [UInt8]) throws {
        try ensureOpen()
        guard bytes.count % 40 == 0 else { throw Error.unalignedCompressed }
        guard Int64(bytes.count) <= Int64.max - totalCompressedBytes else { throw Error.invalidConfiguration }
        do {
            try bytes.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let remaining = try remainingBytes(total: totalCompressedBytes, frameBytes: 40, limit: compressedLimit, current: compressed?.bytes ?? 0)
                    let count = min(remaining, raw.count - offset)
                    try checkSpace(count)
                    if compressed == nil { compressed = try create(segmentName("compressed", compressedCount, ".siren.part"), in: audioDirectory(total: totalCompressedBytes, frameBytes: 40)) }
                    guard let file = compressed else { throw Error.io }
                    try write(raw.baseAddress!.advanced(by: offset), count: count, to: file)
                    file.bytes += count; totalCompressedBytes += Int64(count); offset += count
                    if count == remaining { try sealCompressed() }
                }
            }
        } catch { hadFailure = true; throw error }
    }

    public func appendPCM(_ data: Data) throws {
        try ensureOpen()
        guard data.count % 2 == 0 else { throw Error.unalignedPCM }
        guard Int64(data.count) <= Int64.max - pcmTimelineBytes else { throw Error.invalidConfiguration }
        do {
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let remaining = try remainingPCMBytes()
                    let count = min(remaining, raw.count - offset)
                    try checkSpace(count + (pcm == nil ? 44 : 0))
                    if pcm == nil {
                        pcmSourceStartBytes = pcmTimelineBytes
                        pcm = try create(segmentName("pcm", closedPCMCount, ".wav.part"), in: audioDirectory(total: pcmTimelineBytes, frameBytes: 640))
                        let header = wavHeader(0)
                        try header.withUnsafeBytes { try write($0.baseAddress!, count: $0.count, to: pcm!) }
                    }
                    guard let file = pcm else { throw Error.io }
                    try write(raw.baseAddress!.advanced(by: offset), count: count, to: file)
                    file.bytes += count; totalPCMBytes += Int64(count); pcmTimelineBytes += Int64(count); offset += count
                    if count == remaining { try sealPCM() }
                }
            }
        } catch { hadFailure = true; throw error }
    }

    /// A valid maximum-rate frame was fully decoded under the codec's normal budget rule.
    /// Aggregate only: even a stream of saturated frames cannot create unbounded journal traffic.
    public func noteValidSaturation(sourceFrame:Int64)throws {
        try ensureOpen()
        guard sourceFrame>=0,sourceFrame>lastSaturationFrame,pcmTimelineBytes%640==0,
              sourceFrame==pcmTimelineBytes/640-1,validSaturationFrames<Int64.max else{throw Error.invalidConfiguration}
        validSaturationFrames+=1;lastSaturationFrame=sourceFrame
    }

    /// Record missing 20ms codec frames without synthesizing audio. Must be called
    /// on the same serial queue as appendPCM; invalid input never advances clocks.
    public func skipPCMFrames(startFrame: Int64, count: Int64) throws {
        try ensureOpen()
        guard pcmTimelineBytes % 640 == 0, startFrame == pcmTimelineBytes / 640,
              count > 0, count <= (Int64.max - pcmTimelineBytes) / 640,
              count <= Int64.max - missingPCMFrames else { throw Error.invalidConfiguration }
        do {
            try sealPCM()
            var record = snapshot("pcm_gap")
            record["startFrame"] = startFrame
            record["frameCount"] = count
            record["durationSeconds"] = Double(count) * 0.02
            try appendRecord(record)
            pcmTimelineBytes += count * 640
            missingPCMFrames += count
        } catch { hadFailure = true; throw error }
    }

    /// `complete: true` is the caller's explicit confirmation that the tail is complete
    /// and external decoding was validated. Byte-count equality alone is not that proof.
    /// Even when incomplete, sealed segments are valid *prefixes*, not a complete session.
    public func finish(complete: Bool, reason: String) throws {
        guard !ended else { throw Error.closed }
        ended = true
        var firstError: Swift.Error?
        do { try sealCompressed() } catch { firstError = error; hadFailure = true }
        do { try sealPCM() } catch { if firstError == nil { firstError = error }; hadFailure = true }
        let frames = totalCompressedBytes / 40
        let consistent = missingPCMFrames == 0 && frames <= Int64.max / 640 && frames * 640 == totalPCMBytes
        let timelineConsistent = frames <= Int64.max / 640 && frames * 640 == pcmTimelineBytes
        let verified = complete && totalCompressedBytes > 0 && consistent && !hadFailure
        // Explicit gaps are an expected incomplete recording, not a fatal stream error.
        let gapsOnly = missingPCMFrames > 0 && timelineConsistent && !hadFailure && firstError == nil
        if complete && !verified && !gapsOnly && firstError == nil { firstError = Error.inconsistentStreams }
        // Only fixed non-sensitive codes are persisted; arbitrary caller text is discarded.
        let callerReason = ["finished", "cancelled", "disk_space", "disconnected", "decode_error", "io_error", "interrupted", "transport_unconfirmed", "device_ended_without_stop", "start_unconfirmed", "tail_unconfirmed"].contains(reason) ? reason : "unspecified"
        let safeReason = complete && gapsOnly && !["disk_space", "io_error", "decode_error"].contains(callerReason) ? "audio_gaps" : callerReason
        var record = snapshot(verified ? "complete" : "incomplete")
        record["complete"] = verified
        record["callerConfirmedTailAndDecode"] = complete
        record["countsMatch"] = consistent
        record["timelineCountsMatch"] = timelineConsistent
        record["reason"] = safeReason
        // Sealing/termination metadata is best-effort even after a reserve failure:
        // no new audio is accepted, and every real I/O failure is still returned.
        do { try appendRecord(record) }
        catch {
            if firstError == nil { firstError = error }
            record["complete"] = false
            record["state"] = "incomplete"
            // A termination I/O failure outranks the nonfatal audio-gap reason.
            if record["reason"] as? String == "audio_gaps" { record["reason"] = "io_error" }
        }
        do {
            let final = try create(layout == .fixedSession ? "manifest.json.part" : "manifest.json")
            let json: Data
            do { json = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) }
            catch { throw Error.io }
            try json.withUnsafeBytes { try write($0.baseAddress!, count: $0.count, to: final) }
            if layout == .fixedSession { try promote(final, to: "manifest.json") }
            else { try closeFile(final) }
        } catch { if firstError == nil { firstError = error } }
        do { if let journal { try closeFile(journal) } }
        catch { if firstError == nil { firstError = error } }
        if let firstError { throw firstError }
    }

    private func ensureOpen() throws {
        guard !ended else { throw Error.closed }
        guard !hadFailure else { throw Error.failed }
    }
    private func checkSpace(_ bytes: Int) throws {
        let available: Int64
        do { available = try spaceAvailable() } catch { throw Error.capacityUnavailable }
        guard available >= reserveBytes, Int64(bytes) <= available - reserveBytes else { throw Error.insufficientSpace }
    }
    /// A frame belongs to the civil day containing its start. If midnight falls
    /// inside a frame, the following frame is the first one routed to the next day.
    /// PCM callbacks may split a frame into individual samples; no buffering/zeros.
    private func remainingBytes(total: Int64, frameBytes: Int, limit: Int, current: Int) throws -> Int {
        guard dailyFolders else { return limit - current }
        let routing = try Self.dayRouting(start: captureStartDate, frame: total / Int64(frameBytes), calendar: archiveCalendar)
        guard routing.nextFrame < Int64.max / Int64(frameBytes) else { throw Error.invalidConfiguration }
        let bytesUntilDay = routing.nextFrame * Int64(frameBytes) - total
        guard bytesUntilDay > 0 else { throw Error.invalidConfiguration }
        return min(limit - current, Int(min(bytesUntilDay, Int64(Int.max))))
    }

    /// Preserve legacy midnight resets while measuring segment boundaries in the
    /// original clock, never in actual written bytes (which omit gaps).
    private func remainingPCMBytes() throws -> Int {
        var origin: Int64 = 0
        if dailyFolders {
            let routing = try Self.dayRouting(start: captureStartDate, frame: pcmTimelineBytes / 640, calendar: archiveCalendar)
            let dayStart = archiveCalendar.startOfDay(for: routing.date)
            let frame = ceil(dayStart.timeIntervalSince(captureStartDate) * 50 - 0.00001)
            guard frame.isFinite, frame < Double(Int64.max / 640) else { throw Error.invalidConfiguration }
            if frame > 0 { origin = Int64(frame) * 640 }
        }
        let current = Int((pcmTimelineBytes - origin) % Int64(pcmLimit))
        return try remainingBytes(total: pcmTimelineBytes, frameBytes: 640, limit: pcmLimit, current: current)
    }

    /// Internal pure seam: multi-day/DST routing can be tested without writing
    /// gigabytes of synthetic audio. Both real streams use this same calculation.
    static func dayRouting(start: Date, frame: Int64, calendar: Calendar) throws -> (date: Date, nextFrame: Int64) {
        guard start.timeIntervalSince1970.isFinite, frame >= 0 else { throw Error.invalidConfiguration }
        let date = start.addingTimeInterval(Double(frame) / 50)
        guard let day = calendar.dateInterval(of: .day, for: date) else { throw Error.invalidConfiguration }
        let untilEnd = day.end.timeIntervalSince(start) * 50
        guard untilEnd.isFinite, untilEnd > Double(frame), untilEnd < Double(Int64.max) else { throw Error.invalidConfiguration }
        // Date's floating point representation may put an exact 20ms midnight
        // a few microframes past an integer. Never split within a codec frame.
        let next = Int64(ceil(untilEnd - 0.00001))
        guard next > frame else { throw Error.invalidConfiguration }
        return (date, next)
    }

    private func audioDirectory(total: Int64, frameBytes: Int) throws -> RecordingFolders.DirectoryHandle {
        guard dailyFolders else { return directoryHandle }
        let routing = try Self.dayRouting(start: captureStartDate, frame: total / Int64(frameBytes), calendar: archiveCalendar)
        let day = RecordingFolders.dayURL(root: rootHandle.url, date: routing.date, calendar: archiveCalendar).lastPathComponent
        // Reuse either live stream's handle. A leading stream can cross any number
        // of days without retaining their handles or a segment/date array.
        for candidate in [directoryHandle, compressed?.directory, pcm?.directory].compactMap({ $0 }) {
            if candidate.url.deletingLastPathComponent().lastPathComponent == day {
                try candidate.verify(); return candidate
            }
        }
        let identity = try recordedDirectory(day: day)
        let parent = try RecordingFolders.child(rootHandle, name: day, existing: true)
        let result = try RecordingFolders.child(parent, name: sessionName, existing: identity != nil)
        if let identity {
            guard identity["device"] as? UInt64 == UInt64(result.device),
                  identity["inode"] as? UInt64 == UInt64(result.inode),
                  identity["dayDevice"] as? UInt64 == UInt64(parent.device),
                  identity["dayInode"] as? UInt64 == UInt64(parent.inode) else { throw Error.unsafePath }
        } else { try recordDirectory(result) }
        return result
    }

    private func recordDirectory(_ handle: RecordingFolders.DirectoryHandle) throws {
        guard let parent = handle.parent else { throw Error.unsafePath }
        try appendRecord(["state": "directory", "day": parent.url.lastPathComponent,
                          "device": UInt64(handle.device), "inode": UInt64(handle.inode),
                          "dayDevice": UInt64(parent.device), "dayInode": UInt64(parent.inode)])
    }

    /// Identity history lives on disk, not in an ever-growing array of days/FDs.
    /// Reopening a day after raw/PCM diverge checks the original inode, including
    /// the day parent. Reads use pread so journal append ordering is unchanged.
    private func recordedDirectory(day: String) throws -> [String: Any]? {
        guard let journal else { throw Error.io }
        try verify(journal)
        var position: off_t = 0
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = pread(journal.fd, &buffer, buffer.count, position)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Error.io }
            if count == 0 { return nil }
            position += off_t(count)
            pending.append(contentsOf: buffer.prefix(count))
            while let end = pending.firstIndex(of: 10) {
                let line = pending.prefix(upTo: end)
                guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw Error.io }
                if record["state"] as? String == "directory", record["day"] as? String == day { return record }
                pending.removeSubrange(...end)
            }
            guard pending.count < 16384 else { throw Error.io }
        }
    }

    private func create(_ name: String, appendOnly: Bool = false, in target: RecordingFolders.DirectoryHandle? = nil) throws -> OwnedFile {
        let target = target ?? directoryHandle
        try target.verify()
        let directoryFD = target.fd
        let flags = (appendOnly && dailyFolders ? O_RDWR : O_WRONLY) | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | (appendOnly ? O_APPEND : 0)
        let fd = openat(directoryFD, name, flags, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? Error.alreadyExists : Error.io }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, fchmod(fd, 0o600) == 0 else {
            Darwin.close(fd); throw Error.io
        }
        return OwnedFile(fd: fd, name: name, info: info, directory: target)
    }
    private func verify(_ file: OwnedFile) throws {
        try file.directory.verify()
        let directoryFD = file.directory.fd
        var path = stat()
        guard fstatat(directoryFD, file.name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              path.st_mode & S_IFMT == S_IFREG, path.st_dev == file.device,
              path.st_ino == file.inode, path.st_nlink == 1 else { throw Error.unsafePath }
        if file.fd >= 0 {
            var handle = stat()
            guard fstat(file.fd, &handle) == 0, handle.st_dev == file.device,
                  handle.st_ino == file.inode else { throw Error.unsafePath }
        }
    }
    private func write(_ pointer: UnsafeRawPointer, count: Int, to file: OwnedFile) throws {
        guard !file.damaged else { throw Error.io }
        try verify(file)
        var offset = 0
        while offset < count {
            let written = Darwin.write(file.fd, pointer.advanced(by: offset), count - offset)
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else {
                // A short failed write may end inside a codec frame or PCM sample.
                // Keep that file as .part; never certify it using pre-write counters.
                file.damaged = true
                throw Error.io
            }
            offset += written
        }
    }
    private func closeFile(_ file: OwnedFile) throws {
        guard file.fd >= 0 else { return }
        try verify(file)
        guard fsync(file.fd) == 0 else { throw Error.io }
        let fd = file.fd; file.fd = -1
        guard Darwin.close(fd) == 0 else { throw Error.io }
    }
    private func promote(_ file: OwnedFile, to name: String) throws {
        guard !file.damaged else { throw Error.io }
        try closeFile(file)
        try verify(file)
        let directoryFD = file.directory.fd
        var target = stat()
        guard fstatat(directoryFD, name, &target, AT_SYMLINK_NOFOLLOW) != 0 else { throw Error.alreadyExists }
        guard errno == ENOENT else { throw Error.unsafePath }
        // The kernel's exclusive rename also closes the target check/rename race.
        guard renameatx_np(directoryFD, file.name, directoryFD, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Error.alreadyExists : Error.io
        }
        guard fsync(directoryFD) == 0 else { throw Error.io }
    }
    private func sealCompressed() throws {
        guard let file = compressed else { return }
        try promote(file, to: segmentName("compressed", compressedCount, ".siren"))
        compressed = nil; compressedCount += 1
        try sealedEvent("compressed_prefix", file: file, name: segmentName("compressed", compressedCount - 1, ".siren"))
    }
    private func sealPCM() throws {
        guard let file = pcm else { return }
        guard !file.damaged else { throw Error.io }
        try verify(file)
        guard file.fd >= 0, lseek(file.fd, 0, SEEK_SET) == 0 else { throw Error.io }
        let header = wavHeader(file.bytes)
        try header.withUnsafeBytes { try write($0.baseAddress!, count: $0.count, to: file) }
        let name = segmentName("pcm", closedPCMCount, ".wav")
        try promote(file, to: name)
        pcm = nil; closedPCMCount += 1
        latestPCMURL = file.directory.url.appendingPathComponent(name)
        try sealedEvent("pcm_prefix", file: file, name: name)
    }
    private func segmentName(_ kind: String, _ index: Int, _ suffix: String) -> String {
        String(format: "%@-%08lld%@", kind, Int64(index), suffix)
    }
    private func snapshot(_ state: String) -> [String: Any] {
        ["schemaVersion": 1, "layout": layout.rawValue, "sessionID": sessionName,
         "captureStartDate": captureStartDate.timeIntervalSince1970, "timeZone": archiveCalendar.timeZone.identifier,
         "timestamp": Date().timeIntervalSince1970, "state": state,
         "totalCompressedBytes": totalCompressedBytes, "totalPCMBytes": totalPCMBytes,
         "pcmTimelineBytes": pcmTimelineBytes, "missingPCMFrames": missingPCMFrames,"validSaturationFrames":validSaturationFrames,
         "closedCompressedCount": compressedCount, "closedPCMCount": closedPCMCount,
         "complete": false]
    }
    private func sealedEvent(_ state: String, file: OwnedFile, name: String) throws {
        var record = snapshot(state)
        record["name"] = name
        if state == "pcm_prefix" {
            record["sourceStartFrame"] = pcmSourceStartBytes / 640
            record["sourceStartSeconds"] = Double(pcmSourceStartBytes) / 32000
            record["pcmBytes"] = file.bytes
        }
        if dailyFolders {
            record["path"] = file.directory.url.deletingLastPathComponent().lastPathComponent + "/" + sessionName + "/" + name
        }
        if layout == .fixedSession {
            try file.directory.verify()
            var info = stat()
            guard fstatat(file.directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_dev == file.device, info.st_ino == file.inode else { throw Error.unsafePath }
            record["fileIdentity"] = ["device": UInt64(info.st_dev), "inode": UInt64(info.st_ino),
                "size": Int64(info.st_size), "mtime": Int64(info.st_mtimespec.tv_sec), "mtimeNS": Int64(info.st_mtimespec.tv_nsec),
                "ctime": Int64(info.st_ctimespec.tv_sec), "ctimeNS": Int64(info.st_ctimespec.tv_nsec)] as [String: Any]
        }
        try appendRecord(record)
    }
    private func event(_ state: String) throws { try appendRecord(snapshot(state)) }
    private func appendRecord(_ record: [String: Any]) throws {
        guard let journal else { throw Error.io }
        var line: Data
        do { line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) }
        catch { throw Error.io }
        line.append(10)
        try line.withUnsafeBytes { try write($0.baseAddress!, count: $0.count, to: journal) }
        guard fsync(journal.fd) == 0 else { throw Error.io }
    }
    private func wavHeader(_ bytes: Int) -> Data {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { data.append(UInt8(value & 255)); data.append(UInt8(value >> 8)) }
        func u32(_ value: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8((value >> shift) & 255)) } }
        text("RIFF"); u32(UInt32(bytes) + 36); text("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        text("data"); u32(UInt32(bytes))
        return data
    }
}
