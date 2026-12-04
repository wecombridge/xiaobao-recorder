import Foundation
import XCTest
import Darwin
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

/// Synthetic zero/pattern PCM only. Never opens the user's recording library.
final class SessionStorageTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SessionStorageTests-" + UUID().uuidString)
        try RecordingFolders.prepareRoot(root: url)
        return url
    }
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: text)!
    }
    private func identity(_ url: URL) throws -> [String: Any] {
        var info = stat(); guard lstat(url.path, &info) == 0 else { throw SessionStorageError.io }
        return ["device": UInt64(info.st_dev), "inode": UInt64(info.st_ino), "size": Int64(info.st_size),
                "mtime": Int64(info.st_mtimespec.tv_sec), "mtimeNS": Int64(info.st_mtimespec.tv_nsec),
                "ctime": Int64(info.st_ctimespec.tv_sec), "ctimeNS": Int64(info.st_ctimespec.tv_nsec)]
    }
    private func archive(_ root: URL, start: Date? = nil, complete: Bool = true, frames: Int = 101) throws -> ContinuousArchive {
        let a = try ContinuousArchive(parent: root, segmentSeconds: 1, layout: .fixedSession,
                                      archiveStartDate: start ?? date("2026-12-01T23:59:59.980Z"), archiveCalendar: utc, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 7, count: frames * 40))
        try a.appendPCM(Data((0..<(frames * 640)).map { UInt8($0 % 251) }))
        try a.finish(complete: complete, reason: complete ? "finished" : "interrupted")
        return a
    }
    private func record(_ root: URL) throws -> SessionRecord { try XCTUnwrap(SessionLibrary.scan(root: root).first) }
    func testFixedSessionMidnightAndMetadata() throws {
        let p = try root(), a = try archive(p)
        let days = try FileManager.default.contentsOfDirectory(atPath: p.path)
        XCTAssertEqual(days, ["2026-12-01"])
        let r = try record(p)
        XCTAssertEqual(r.directory, a.directory)
        XCTAssertEqual(r.directories.count, 1)
        XCTAssertTrue(r.isComplete); XCTAssertTrue(r.canProcess); XCTAssertFalse(r.isLegacySplit)
        XCTAssertEqual(r.durationSeconds, 2.02, accuracy: 0.00001)
        XCTAssertEqual(a.closedPCMCount, 3)
    }
    func testFixedSessionDSTAndCaptureAnchorDoNotMoveDirectory() throws {
        for epoch in ["2026-03-08T06:59:59Z", "2026-11-01T05:59:59Z"] {
            let p = try root(); var c = utc; c.timeZone = TimeZone(identifier: "America/New_York")!
            let a = try ContinuousArchive(parent: p, segmentSeconds: 1, layout: .fixedSession, archiveStartDate: date(epoch), archiveCalendar: c, reserveBytes: 0)
            let directory = a.directory
            try a.setCaptureStartDate(date(epoch).addingTimeInterval(86400))
            try a.appendCompressed(Array(repeating: 0, count: 4040)); try a.appendPCM(Data(repeating: 0, count: 64640))
            try a.finish(complete: true, reason: "finished")
            XCTAssertEqual(a.latestPCMURL?.deletingLastPathComponent(), directory)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.path).count, 1)
        }
    }
    func testFixedSessionRejectsSymlinkRootAndDay() throws {
        let p = try root(), target = try root()
        let link = p.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try ContinuousArchive(parent: link, layout: .fixedSession, reserveBytes: 0))
        try FileManager.default.createSymbolicLink(at: p.appendingPathComponent("2026-12-01"), withDestinationURL: target)
        XCTAssertThrowsError(try archive(p))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }
    func testScanIsReadOnlyAndSortsSessions() throws {
        let p = try root()
        _ = try archive(p, start: date("2026-12-01T12:00:00Z"))
        _ = try archive(p, start: date("2026-12-02T12:00:00Z"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: p.path).sorted()
        XCTAssertEqual(chmod(p.path, 0o500), 0)
        let records = try SessionLibrary.scan(root: p)
        XCTAssertEqual(records.count, 2); XCTAssertGreaterThan(records[0].startedAt, records[1].startedAt)
        XCTAssertEqual(before, try FileManager.default.subpathsOfDirectory(atPath: p.path).sorted())
        XCTAssertEqual(chmod(p.path, 0o700), 0)
    }
    func testLegacySplitIsOneReadOnlyRecord() throws {
        let p = try root()
        let a = try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: date("2026-12-01T23:59:59Z"), archiveCalendar: utc, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 4040)); try a.appendPCM(Data(repeating: 0, count: 64640)); try a.finish(complete: true, reason: "finished")
        let r = try record(p)
        XCTAssertEqual(r.directories.count, 2); XCTAssertTrue(r.isLegacySplit); XCTAssertFalse(r.canProcess)
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: r))
    }
    func testPartialAndIncompleteNeverProcess() throws {
        let p = try root(); let a = try archive(p, complete: false)
        XCTAssertFalse(try record(p).canProcess)
        let manifest = a.directory.appendingPathComponent("manifest.json")
        try Data("{\"complete\":true".utf8).write(to: manifest)
        XCTAssertFalse(try record(p).canProcess)
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: record(p)))
    }
    func testMissingManifestAndGapsNeverProcess() throws {
        let p = try root()
        let a = try ContinuousArchive(parent: p, layout: .fixedSession, archiveStartDate: date("2026-12-01T12:00:00Z"), archiveCalendar: utc, reserveBytes: 0)
        XCTAssertFalse(try record(p).canProcess)
        try a.appendCompressed(Array(repeating: 0, count: 80)); try a.skipPCMFrames(startFrame: 0, count: 1); try a.appendPCM(Data(repeating: 0, count: 640)); try a.finish(complete: true, reason: "finished")
        let r = try record(p); XCTAssertTrue(r.hasGaps); XCTAssertFalse(r.canProcess)
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: r))
    }
    func testMergeStreamsSamplesAndRetainsSegments() throws {
        let p = try root(), a = try archive(p)
        let before = try FileManager.default.contentsOfDirectory(atPath: a.directory.path).filter { $0.hasPrefix("pcm-") }.sorted()
        let r = try record(p), url = try SessionAudioMerge.merge(session: r)
        XCTAssertEqual(url.lastPathComponent, "audio.wav")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(data.dropFirst(44), Data((0..<(101 * 640)).map { UInt8($0 % 251) }))
        XCTAssertEqual(before, try FileManager.default.contentsOfDirectory(atPath: a.directory.path).filter { $0.hasPrefix("pcm-") }.sorted())
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try SessionAudioMerge.merge(session: r), url) // verified idempotent reuse
    }
    func testMergeRejectsExistingUnownedAudioAndPart() throws {
        for name in ["audio.wav", "audio.wav.part"] {
            let p = try root(), a = try archive(p)
            let url = a.directory.appendingPathComponent(name); try Data([99]).write(to: url)
            XCTAssertThrowsError(try SessionAudioMerge.merge(session: record(p)))
            XCTAssertEqual(try Data(contentsOf: url), Data([99]))
        }
    }
    func testMergeRejectsHeaderMutationSymlinkHardlinkAndReplacement() throws {
        for mode in ["header", "symlink", "hardlink", "replacement"] {
            let p = try root(), a = try archive(p), r = try record(p)
            let source = a.directory.appendingPathComponent("pcm-00000000.wav")
            if mode == "header" { let h = try FileHandle(forWritingTo: source); try h.write(contentsOf: Data([0])); try h.close() }
            else if mode == "hardlink" { try FileManager.default.linkItem(at: source, to: a.directory.appendingPathComponent("extra")) }
            else {
                let saved = source.appendingPathExtension("saved")
                try FileManager.default.moveItem(at: source, to: saved)
                if mode == "symlink" { try FileManager.default.createSymbolicLink(at: source, withDestinationURL: saved) }
                else { try Data(contentsOf: saved).write(to: source) } // valid bytes, different inode must still fail
            }
            XCTAssertThrowsError(try SessionAudioMerge.merge(session: r))
            XCTAssertFalse(FileManager.default.fileExists(atPath: a.directory.appendingPathComponent("audio.wav").path))
        }
    }
    func testMergeRejectsJournalPathTamperAndCounts() throws {
        for mode in ["path", "count", "truncated"] {
            let p = try root(), a = try archive(p), r = try record(p)
            let journal = a.directory.appendingPathComponent("events.jsonl")
            var lines = try String(contentsOf: journal, encoding: .utf8).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
            if mode == "truncated" { lines.removeLast() }
            else if let i = lines.firstIndex(where: { $0["state"] as? String == "pcm_prefix" }) {
                if mode == "path" { lines[i]["path"] = "../outside.wav" }
                else { lines[i]["pcmBytes"] = 2 }
            }
            var bytes = Data(); for line in lines { bytes.append(try JSONSerialization.data(withJSONObject: line)); bytes.append(10) }; try bytes.write(to: journal)
            XCTAssertThrowsError(try SessionAudioMerge.merge(session: r))
        }
    }
    func testMergeRIFFLimitWithoutLargeAllocation() throws {
        XCTAssertEqual(try SessionAudioMerge.checkedRIFFSize(pcmBytes: 640), 676)
        XCTAssertThrowsError(try SessionAudioMerge.checkedRIFFSize(pcmBytes: Int64(UInt32.max)))
        XCTAssertThrowsError(try SessionAudioMerge.checkedRIFFSize(pcmBytes: -2))
        XCTAssertThrowsError(try SessionAudioMerge.checkedRIFFSize(pcmBytes: 3))
    }
    func testSparseOverFourGiBSessionFailsBeforeCopyingPCM() throws {
        let p = try root(), sample = try archive(p, frames: 1)
        var terminal = try JSONSerialization.jsonObject(with: Data(contentsOf: sample.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        let name = "session-" + UUID().uuidString.lowercased()
        let directory = p.appendingPathComponent("2026-12-01").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let count = 225, pcmPerSegment: Int64 = 600 * 32000, rawPerSegment: Int64 = 600 * 2000
        terminal["sessionID"] = name; terminal["totalPCMBytes"] = Int64(count) * pcmPerSegment
        terminal["pcmTimelineBytes"] = Int64(count) * pcmPerSegment; terminal["totalCompressedBytes"] = Int64(count) * rawPerSegment
        terminal["closedPCMCount"] = count; terminal["closedCompressedCount"] = count
        var started = terminal; started["state"] = "started"; started["complete"] = false
        var events: [[String: Any]] = [started]
        for index in 0..<count {
            let pcmName = String(format: "pcm-%08d.wav", index), rawName = String(format: "compressed-%08d.siren", index)
            for (fileName, size) in [(pcmName, pcmPerSegment + 44), (rawName, rawPerSegment)] {
                let fd = open(directory.appendingPathComponent(fileName).path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                XCTAssertGreaterThanOrEqual(fd, 0)
                if fd >= 0 { XCTAssertEqual(ftruncate(fd, off_t(size)), 0); XCTAssertEqual(close(fd), 0) }
            }
            var raw = terminal; raw["state"] = "compressed_prefix"; raw["complete"] = false; raw["name"] = rawName
            raw["fileIdentity"] = try identity(directory.appendingPathComponent(rawName)); events.append(raw)
            var pcm = terminal; pcm["state"] = "pcm_prefix"; pcm["complete"] = false; pcm["name"] = pcmName
            pcm["sourceStartFrame"] = Int64(index) * pcmPerSegment / 640; pcm["pcmBytes"] = pcmPerSegment
            pcm["fileIdentity"] = try identity(directory.appendingPathComponent(pcmName)); events.append(pcm)
        }
        events.append(terminal)
        var journal = Data(); for event in events { journal.append(try JSONSerialization.data(withJSONObject: event)); journal.append(10) }
        try journal.write(to: directory.appendingPathComponent("events.jsonl")); try JSONSerialization.data(withJSONObject: terminal).write(to: directory.appendingPathComponent("manifest.json"))
        let record = try SessionLibrary.session(at: directory)
        XCTAssertTrue(record.canProcess) // metadata/stat scan never reads the sparse PCM payloads
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: record)) { XCTAssertEqual($0 as? SessionStorageError, .riffLimitExceeded) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("audio.wav.part").path))
    }
    func testArtifactsExclusiveNamesTitleAndPrivacy() throws {
        let p = try root(), a = try archive(p), store = try SessionArtifactStore(sessionDirectory: a.directory)
        let run = try store.createRun()
        XCTAssertNil(try store.readArtifact(runID: run, name: "transcript.txt"))
        let transcript = try store.writeArtifact(runID: run, name: "transcript.txt", data: Data("synthetic".utf8))
        XCTAssertEqual(try store.readArtifact(runID: run, name: "transcript.txt"), Data("synthetic".utf8))
        XCTAssertThrowsError(try store.readArtifact(runID: run, name: "../manifest.json"))
        XCTAssertEqual(try String(contentsOf: transcript, encoding: .utf8), "synthetic")
        XCTAssertThrowsError(try store.writeArtifact(runID: run, name: "transcript.txt", data: Data([0])))
        XCTAssertThrowsError(try store.writeArtifact(runID: run, name: "../../manifest.json", data: Data()))
        XCTAssertThrowsError(try store.writeArtifact(runID: run, name: "manifest.json", data: Data()))
        XCTAssertThrowsError(try store.writeArtifact(runID: "../escape", name: "minutes.md", data: Data()))
        try store.setTitle("合成测试会议")
        XCTAssertEqual(try record(p).title, "合成测试会议")
        try store.setTitle("修改后的标题")
        XCTAssertEqual(try record(p).title, "修改后的标题")
        XCTAssertThrowsError(try store.setTitle("bad\nname"))
        XCTAssertThrowsError(try store.writeTask(runID: run, task: ["signedURL": "https://secret"]))
        _ = try store.writeTask(runID: run, task: ["state": "pending", "provider": "dashscope", "model": "paraformer-v2"])
    }
    func testTaskRevisionRecoveryAndStrictSchema() throws {
        let p = try root(), a = try archive(p), store = try SessionArtifactStore(sessionDirectory: a.directory)
        let run = try store.createRun()
        XCTAssertNil(try store.readTask(runID: run))
        _ = try store.writeTask(runID: run, task: ["state": "created", "provider": "dashscope", "inputSHA256": String(repeating: "a", count: 64)])
        _ = try store.writeTask(runID: run, task: ["state": "submitting", "objectKey": "xiaobao/run-1/audio.wav", "inputBytes": "64640"])
        let reopened = try SessionArtifactStore(sessionDirectory: a.directory)
        XCTAssertEqual(try reopened.readTask(runID: run)?["state"], "submitting")
        XCTAssertEqual(try reopened.latestRunID(), run)
        XCTAssertEqual(try reopened.listRuns(), [run])
        for task in [["state": "anything"], ["state": "created", "inputBytes": "-1"], ["state": "created", "taskID": "../secret"], ["state": "created", "provider": "other"], ["state": "created", "inputSHA256": "short"], ["state": "created", "objectKey": "../escape"], ["state": "created", "model": "key-secret"]] {
            XCTAssertThrowsError(try reopened.writeTask(runID: run, task: task))
        }
        let checkpoint = a.directory.appendingPathComponent("ai").appendingPathComponent(run).appendingPathComponent("task-00000001.json")
        try Data("{}".utf8).write(to: checkpoint, options: .atomic)
        XCTAssertThrowsError(try store.readTask(runID: run))
    }
    func testPublishingFinalArtifactsAndUnownedOutputs() throws {
        let p = try root(), a = try archive(p), store = try SessionArtifactStore(sessionDirectory: a.directory)
        let run = try store.createRun(), data = Data("only synthetic".utf8)
        let output = try store.publishArtifact(runID: run, name: "summary.md", data: data)
        XCTAssertEqual(output.deletingLastPathComponent(), a.directory)
        XCTAssertEqual(try store.publishArtifact(runID: run, name: "summary.md", data: data), output)
        XCTAssertThrowsError(try store.publishArtifact(runID: run, name: "summary.md", data: Data([0])))
        XCTAssertThrowsError(try store.publishArtifact(runID: run, name: "audio.wav", data: data))
        _ = try store.writeArtifact(runID: run, name: "minutes-level01-chunk00001.md", data: data)
        XCTAssertThrowsError(try store.publishArtifact(runID: run, name: "minutes-level01-chunk00001.md", data: data))
        let unknown = a.directory.appendingPathComponent("minutes.md"); try Data([99]).write(to: unknown)
        XCTAssertThrowsError(try store.publishArtifact(runID: run, name: "minutes.md", data: data))
        XCTAssertEqual(try Data(contentsOf: unknown), Data([99]))
        try FileManager.default.linkItem(at: output, to: a.directory.appendingPathComponent("unexpected-copy"))
        XCTAssertThrowsError(try store.publishArtifact(runID: run, name: "summary.md", data: data))
    }
    func testProcessingLockExcludesSecondWriterAndAllowsRelease() throws {
        let p = try root(), a = try archive(p)
        let first = try SessionArtifactStore(sessionDirectory: a.directory), second = try SessionArtifactStore(sessionDirectory: a.directory)
        var lock: SessionProcessingLock? = try first.acquireProcessingLock()
        try lock?.verify()
        XCTAssertThrowsError(try second.acquireProcessingLock()) { XCTAssertEqual($0 as? SessionStorageError, .busy) }
        lock = nil
        let acquired = try second.acquireProcessingLock(); try acquired.verify()
        let run = try second.createRun()
        _ = try second.writeTask(runID: run, task: ["state": "created", "configurationSHA256": String(repeating: "b", count: 64)])
        XCTAssertThrowsError(try second.writeTask(runID: run, task: ["state": "created", "configurationSHA256": "invalid"]))
    }
    func testArtifactReadRejectsTamperAndBounds() throws {
        let p = try root(), a = try archive(p), store = try SessionArtifactStore(sessionDirectory: a.directory)
        let run = try store.createRun()
        XCTAssertThrowsError(try store.writeArtifact(runID: run, name: "minutes.md", data: Data(repeating: 0, count: 2 * 1024 * 1024 + 1)))
        let file = try store.writeArtifact(runID: run, name: "summary-level1-chunk1.md", data: Data("fake".utf8))
        XCTAssertEqual(try store.readArtifact(runID: run, name: "summary-level1-chunk1.md"), Data("fake".utf8))
        try Data("fake".utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try store.readArtifact(runID: run, name: "summary-level1-chunk1.md"))
    }
    func testStatOnlyScanRetainsUnsafeSessionRows() throws {
        let p = try root(), target = try root()
        let day = p.appendingPathComponent("2026-12-01")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let linked = day.appendingPathComponent("session-" + UUID().uuidString.lowercased())
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
        let record = try self.record(p)
        XCTAssertEqual(record.state, .unsafePath); XCTAssertFalse(record.canProcess)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }
    func testReplacedSealedSourceBeforeScanIsNotProcessable() throws {
        let p = try root(), a = try archive(p)
        let source = a.directory.appendingPathComponent("pcm-00000000.wav")
        let bytes = try Data(contentsOf: source)
        try bytes.write(to: source, options: .atomic) // identical content, different inode before first scan
        XCTAssertFalse(try record(p).canProcess)
    }
    func testMalformedWAVBeforeScanAndOutputTamperRejected() throws {
        let p = try root(), a = try archive(p)
        let source = a.directory.appendingPathComponent("pcm-00000000.wav")
        let original = try Data(contentsOf: source)
        let handle = try FileHandle(forWritingTo: source); try handle.write(contentsOf: Data([0])); try handle.close()
        let record = try self.record(p)
        XCTAssertFalse(record.canProcess) // stat identity detects post-seal modification without reading the WAV header
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: record)) { XCTAssertEqual($0 as? SessionStorageError, .incompleteSession) }
        // A failed merge keeps its .part, so a separate synthetic session tests successful-output tampering.
        let secondRoot = try root(); _ = try archive(secondRoot)
        let second = try self.record(secondRoot), output = try SessionAudioMerge.merge(session: second)
        let secondHandle = try FileHandle(forWritingTo: output); try secondHandle.seek(toOffset: 44); try secondHandle.write(contentsOf: Data([99])); try secondHandle.close()
        XCTAssertThrowsError(try SessionAudioMerge.merge(session: second))
        XCTAssertEqual(original.count, 32044)
    }
    func testArtifactDirectoryAndFileTamperingFailClosed() throws {
        let p = try root(), a = try archive(p), store = try SessionArtifactStore(sessionDirectory: a.directory)
        let run = try store.createRun()
        let runURL = a.directory.appendingPathComponent("ai").appendingPathComponent(run)
        let target = runURL.appendingPathComponent("minutes.md"), sentinel = a.directory.appendingPathComponent("sentinel")
        try Data([99]).write(to: sentinel); try FileManager.default.createSymbolicLink(at: target, withDestinationURL: sentinel)
        XCTAssertThrowsError(try store.writeArtifact(runID: run, name: "minutes.md", data: Data([0])))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([99]))
        let old = a.directory.appendingPathExtension("preserved")
        try FileManager.default.moveItem(at: a.directory, to: old)
        try FileManager.default.createDirectory(at: a.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertThrowsError(try store.setTitle("must fail"))
    }
}
