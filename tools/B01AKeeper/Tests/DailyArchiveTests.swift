import Foundation
import XCTest
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

final class DailyArchiveTests: XCTestCase {
    private func root() throws -> URL {
        let p = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DailyArchiveTests-\(UUID().uuidString)")
        try RecordingFolders.prepareRoot(root: p)
        return p
    }
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    private func files(_ root: URL, suffix: String) -> [URL] {
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        return e.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    }
    func testMidnightIndependentStreamArrivalAndFragmentedPCM() throws {
        for pcmFirst in [false, true] {
            let p = try root()
            let start = date("2026-12-01T23:59:59Z").addingTimeInterval(0.98)
            let a = try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: start, archiveCalendar: utc, reserveBytes: 0)
            let raw = Array(repeating: UInt8(3), count: 120)
            let pcm = Data(repeating: 4, count: 1920)
            if pcmFirst { try a.appendPCM(pcm.prefix(2)); try a.appendPCM(pcm.dropFirst(2)); try a.appendCompressed(raw) }
            else { try a.appendCompressed(raw); try a.appendPCM(pcm.prefix(642)); try a.appendPCM(pcm.dropFirst(642)) }
            try a.finish(complete: true, reason: "finished")
            let r = files(p, suffix: ".siren"), w = files(p, suffix: ".wav")
            XCTAssertEqual(try r.map { try Data(contentsOf: $0).count }, [40, 80])
            XCTAssertEqual(try w.map { try Data(contentsOf: $0).count - 44 }, [640, 1280])
            XCTAssertTrue(r[0].path.contains("2026-12-01/")); XCTAssertTrue(r[1].path.contains("2026-12-02/"))
            XCTAssertEqual(r[0].deletingLastPathComponent().lastPathComponent, r[1].deletingLastPathComponent().lastPathComponent)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: a.latestPCMURL!.path)[.systemFileNumber] as? NSNumber,
                           try FileManager.default.attributesOfItem(atPath: w.last!.path)[.systemFileNumber] as? NSNumber)
            XCTAssertTrue(a.directory.path.contains("2026-12-01/"))
            let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
            XCTAssertEqual(manifest["complete"] as? Bool, true)
            XCTAssertEqual(manifest["totalPCMBytes"] as? Int, 1920)
        }
    }
    func testFrameRoutingSpansMultipleCivilDaysAndDST() throws {
        let start = date("2026-03-07T23:59:59Z").addingTimeInterval(0.98)
        for zone in ["UTC", "Asia/Shanghai", "America/New_York"] {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!
            for frame: Int64 in [0, 1, 4_320_001, 8_640_001, 12_960_001] {
                let routed = try ContinuousArchive.dayRouting(start: start, frame: frame, calendar: c)
                let expected = start.addingTimeInterval(Double(frame) / 50)
                XCTAssertEqual(c.dateComponents([.year, .month, .day], from: routed.date), c.dateComponents([.year, .month, .day], from: expected))
                XCTAssertGreaterThan(routed.nextFrame, frame)
                let next = start.addingTimeInterval(Double(routed.nextFrame) / 50)
                XCTAssertNotEqual(c.startOfDay(for: next), c.startOfDay(for: expected))
                XCTAssertEqual(c.startOfDay(for: next.addingTimeInterval(-0.02)), c.startOfDay(for: expected))
            }
        }
        var ny = utc; ny.timeZone = TimeZone(identifier: "America/New_York")!
        for (instant, dayFrames) in [("2026-03-08T05:00:00Z", Int64(23 * 3600 * 50)), ("2026-11-01T04:00:00Z", Int64(25 * 3600 * 50))] {
            let result = try ContinuousArchive.dayRouting(start: date(instant), frame: 0, calendar: ny)
            XCTAssertEqual(result.nextFrame, dayFrames)
        }
    }
    func testMidnightAndSixHundredSecondBoundariesCoincideOrOverlap() throws {
        for start in [date("2026-12-01T23:50:00Z"), date("2026-12-01T23:59:59Z").addingTimeInterval(0.98)] {
            let p = try root()
            let a = try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: start, archiveCalendar: utc, reserveBytes: 0)
            let frames = 30_002
            try a.appendCompressed(Array(repeating: 0, count: frames * 40))
            try a.appendPCM(Data(repeating: 0, count: frames * 640))
            try a.finish(complete: true, reason: "finished")
            let rawSizes = try files(p, suffix: ".siren").map { try Data(contentsOf: $0).count }
            let pcmSizes = try files(p, suffix: ".wav").map { try Data(contentsOf: $0).count - 44 }
            XCTAssertEqual(rawSizes.map { $0 / 40 }, pcmSizes.map { $0 / 640 })
            XCTAssertTrue(rawSizes.allSatisfy { $0 > 0 && $0 <= 1_200_000 && $0 % 40 == 0 })
            XCTAssertEqual(rawSizes.reduce(0, +), frames * 40)
            let events = try String(contentsOf: a.directory.appendingPathComponent("events.jsonl"), encoding: .utf8)
            for line in events.split(separator: "\n") {
                let record = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
                if let path = record["path"] as? String {
                    XCTAssertFalse(path.hasPrefix("/"))
                    XCTAssertTrue(FileManager.default.fileExists(atPath: p.appendingPathComponent(path).path))
                }
            }
        }
    }
    func testReleasedDirectoryIdentityRejectsReplacementBeforeLaggingPCM() throws {
        let p = try root()
        let a = try ContinuousArchive(parent: p, segmentSeconds: 1, dailyFolders: true,
                                      archiveStartDate: date("2026-12-01T23:59:59Z").addingTimeInterval(0.98), archiveCalendar: utc, reserveBytes: 0)
        // Day two raw is sealed: its descriptors are released before PCM arrives.
        try a.appendCompressed(Array(repeating: 0, count: 2040))
        let session = p.appendingPathComponent("2026-12-02").appendingPathComponent(a.directory.lastPathComponent)
        let displaced = session.appendingPathExtension("preserved")
        try FileManager.default.moveItem(at: session, to: displaced)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertThrowsError(try a.appendPCM(Data(repeating: 0, count: 32640))) { XCTAssertEqual($0 as? ContinuousArchive.Error, .unsafePath) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: displaced.appendingPathComponent("compressed-00000001.siren").path))
        try a.finish(complete: false, reason: "io_error")
    }
    func testDaySymlinksAndSpaceFailureNeverRedirectOrCertify() throws {
        let p = try root(), target = try root()
        let linkedDay = p.appendingPathComponent("2026-12-02")
        try FileManager.default.createSymbolicLink(at: linkedDay, withDestinationURL: target)
        let a = try ContinuousArchive(parent: p, dailyFolders: true,
                                      archiveStartDate: date("2026-12-01T23:59:59Z").addingTimeInterval(0.98), archiveCalendar: utc, reserveBytes: 0)
        XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 0, count: 80)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
        try a.finish(complete: false, reason: "io_error")
        var available: Int64 = 1_000_000
        let b = try ContinuousArchive(parent: root(), dailyFolders: true,
                                      archiveStartDate: date("2026-12-01T23:59:59Z").addingTimeInterval(0.98), archiveCalendar: utc,
                                      reserveBytes: 100, spaceAvailable: { available })
        try b.appendCompressed(Array(repeating: 0, count: 40)); try b.appendPCM(Data(repeating: 0, count: 640))
        available = 100
        XCTAssertThrowsError(try b.appendCompressed(Array(repeating: 0, count: 40)))
        XCTAssertThrowsError(try b.finish(complete: true, reason: "finished"))
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: b.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        XCTAssertEqual(manifest["complete"] as? Bool, false)
        XCTAssertEqual(manifest["countsMatch"] as? Bool, true)
    }
    func testDailyConfigurationAndOneShotAnchorValidation() throws {
        let p = try root()
        XCTAssertThrowsError(try ContinuousArchive(parent: p, segmentSeconds: 601, dailyFolders: true, reserveBytes: 0))
        let legacy = try ContinuousArchive(parent: p, segmentSeconds: 601, reserveBytes: 0)
        try legacy.finish(complete: false, reason: "cancelled")
        XCTAssertThrowsError(try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: Date(timeIntervalSince1970: .nan), reserveBytes: 0))
        let a = try ContinuousArchive(parent: p, dailyFolders: true, reserveBytes: 0)
        XCTAssertThrowsError(try a.setCaptureStartDate(Date(timeIntervalSince1970: .infinity)))
        try a.setCaptureStartDate(Date())
        XCTAssertThrowsError(try a.setCaptureStartDate(Date()))
        try a.finish(complete: false, reason: "cancelled")
        XCTAssertThrowsError(try a.setCaptureStartDate(Date()))
    }
    func testCaptureAnchorCanChangeOnlyBeforeAudio() throws {
        let p = try root()
        let a = try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: date("2026-12-01T23:59:00Z"), archiveCalendar: utc, reserveBytes: 0)
        try a.setCaptureStartDate(date("2026-12-02T00:00:00Z"))
        try a.appendCompressed(Array(repeating: 0, count: 40))
        XCTAssertThrowsError(try a.setCaptureStartDate(Date()))
        try a.appendPCM(Data(repeating: 0, count: 640))
        try a.finish(complete: true, reason: "finished")
        XCTAssertTrue(files(p, suffix: ".wav")[0].path.contains("2026-12-02/"))
        XCTAssertTrue(a.directory.path.contains("2026-12-01/"))
    }
}
