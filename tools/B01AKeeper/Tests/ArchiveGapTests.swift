import Foundation
import XCTest
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

final class ArchiveGapTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ArchiveGapTests-\(UUID().uuidString)")
        try RecordingFolders.prepareRoot(root: url)
        return url
    }
    private func zerosPCM(_ frames: Int) -> Data { Data(repeating: 0, count: frames * 640) }
    private func files(_ root: URL, _ suffix: String) -> [URL] {
        FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
            .filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    }
    private func records(_ a: ContinuousArchive) throws -> [[String: Any]] {
        try String(contentsOf: a.directory.appendingPathComponent("events.jsonl"), encoding: .utf8).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
    }
    private func manifest(_ a: ContinuousArchive) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
    }
    func testNoGapRetainsCompleteAndActualCounts() throws {
        let a = try ContinuousArchive(parent: root(), reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 80))
        try a.appendPCM(zerosPCM(2))
        try a.finish(complete: true, reason: "finished")
        XCTAssertEqual(a.pcmTimelineBytes, 1280)
        XCTAssertEqual(a.missingPCMFrames, 0)
        let m = try manifest(a)
        XCTAssertEqual(m["complete"] as? Bool, true)
        XCTAssertEqual(m["countsMatch"] as? Bool, true)
        XCTAssertEqual(m["timelineCountsMatch"] as? Bool, true)
    }
    func testNoGapMidnightRetainsLegacyRawSegmentation() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = ISO8601DateFormatter().date(from: "2026-12-01T23:59:59Z")!.addingTimeInterval(0.98)
        let p = try root(), a = try ContinuousArchive(parent: p, segmentSeconds: 1, dailyFolders: true, archiveStartDate: start, archiveCalendar: calendar, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 52 * 40))
        try a.appendPCM(zerosPCM(52))
        try a.finish(complete: true, reason: "finished")
        XCTAssertEqual(try files(p, ".wav").map { (try Data(contentsOf: $0).count - 44) / 640 }, [1, 50, 1])
        XCTAssertEqual(try files(p, ".siren").map { try Data(contentsOf: $0).count / 40 }, [1, 50, 1])
    }
    func testGapAcrossMidnightAnchorsAtMissingFirstFrameOfDay() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = ISO8601DateFormatter().date(from: "2026-12-01T23:59:59Z")!.addingTimeInterval(0.98)
        let p = try root(), a = try ContinuousArchive(parent: p, segmentSeconds: 1, dailyFolders: true, archiveStartDate: start, archiveCalendar: calendar, reserveBytes: 0)
        try a.skipPCMFrames(startFrame: 0, count: 2)
        try a.appendPCM(zerosPCM(50))
        try a.finish(complete: false, reason: "cancelled")
        XCTAssertEqual(try files(p, ".wav").map { (try Data(contentsOf: $0).count - 44) / 640 }, [49, 1])
        XCTAssertEqual(try records(a).filter { $0["state"] as? String == "pcm_prefix" }.map { $0["sourceStartFrame"] as? Int }, [2, 51])
        XCTAssertTrue(files(p, ".wav").allSatisfy { $0.path.contains("/2026-12-02/") })
    }
    func testGapSealsAndNewWAVHasSourcePosition() throws {
        let p = try root(), a = try ContinuousArchive(parent: p, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 120))
        try a.appendPCM(zerosPCM(1))
        try a.skipPCMFrames(startFrame: 1, count: 1)
        XCTAssertEqual(a.closedPCMCount, 1)
        try a.appendPCM(zerosPCM(1))
        try a.finish(complete: true, reason: "finished")
        XCTAssertEqual(try files(p, ".wav").map { try Data(contentsOf: $0).count }, [684, 684])
        XCTAssertEqual(a.totalPCMBytes, 1280)
        XCTAssertEqual(a.pcmTimelineBytes, 1920)
        XCTAssertEqual(a.missingPCMFrames, 1)
        let events = try records(a)
        let gap = events.first { $0["state"] as? String == "pcm_gap" }!
        XCTAssertEqual(gap["startFrame"] as? Int, 1)
        XCTAssertEqual(gap["frameCount"] as? Int, 1)
        XCTAssertEqual(gap["durationSeconds"] as? Double, 0.02)
        XCTAssertEqual(events.filter { $0["state"] as? String == "pcm_prefix" }.map { $0["sourceStartFrame"] as? Int }, [0, 2])
        let m = try manifest(a)
        XCTAssertEqual(m["complete"] as? Bool, false)
        XCTAssertEqual(m["reason"] as? String, "audio_gaps")
        XCTAssertEqual(m["countsMatch"] as? Bool, false)
        XCTAssertEqual(m["timelineCountsMatch"] as? Bool, true)
        XCTAssertEqual(m["missingPCMFrames"] as? Int, 1)
    }
    func testLeadingTrailingAndOnlyGapsCreateNoEmptyWAV() throws {
        for withPCM in [false, true] {
            let p = try root(), a = try ContinuousArchive(parent: p, reserveBytes: 0)
            try a.skipPCMFrames(startFrame: 0, count: 1)
            if withPCM { try a.appendPCM(zerosPCM(1)); try a.skipPCMFrames(startFrame: 2, count: 1) }
            try a.finish(complete: false, reason: "cancelled")
            XCTAssertEqual(files(p, ".wav").count, withPCM ? 1 : 0)
            XCTAssertTrue(files(p, ".part").isEmpty)
        }
    }
    func testInvalidGapsDoNotAdvanceAndClosedGapRejected() throws {
        let a = try ContinuousArchive(parent: root(), reserveBytes: 0)
        for (start, count): (Int64, Int64) in [(1, 1), (-1, 1), (0, 0), (0, -1), (0, Int64.max)] {
            XCTAssertThrowsError(try a.skipPCMFrames(startFrame: start, count: count))
            XCTAssertEqual(a.pcmTimelineBytes, 0)
            XCTAssertEqual(a.missingPCMFrames, 0)
        }
        try a.skipPCMFrames(startFrame: 0, count: 1)
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: 0, count: 1))
        try a.appendPCM(Data(repeating: 0, count: 2))
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: 1, count: 1))
        XCTAssertEqual(a.pcmTimelineBytes, 642)
        try a.finish(complete: false, reason: "cancelled")
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: 1, count: 1))
    }
    func testGapKeepsSixHundredSecondClockNotWrittenByteClock() throws {
        let p = try root(), a = try ContinuousArchive(parent: p, reserveBytes: 0)
        try a.skipPCMFrames(startFrame: 0, count: 29_999)
        try a.appendPCM(zerosPCM(2))
        try a.finish(complete: false, reason: "cancelled")
        XCTAssertEqual(try files(p, ".wav").map { try Data(contentsOf: $0).count }, [684, 684])
        XCTAssertEqual(try records(a).filter { $0["state"] as? String == "pcm_prefix" }.map { $0["sourceStartFrame"] as? Int }, [29_999, 30_000])
    }
    func testGapCrossingBoundaryKeepsNextBoundary() throws {
        let p = try root(), a = try ContinuousArchive(parent: p, reserveBytes: 0)
        try a.appendPCM(zerosPCM(1))
        try a.skipPCMFrames(startFrame: 1, count: 59_998)
        try a.appendPCM(zerosPCM(2))
        try a.finish(complete: false, reason: "cancelled")
        XCTAssertEqual(try files(p, ".wav").map { try Data(contentsOf: $0).count }, [684, 684, 684])
    }
    func testMultiDayGapsRouteAcrossMidnightAndDST() throws {
        for (zone, epoch) in [("UTC", "2026-12-01T23:59:59Z"), ("America/New_York", "2026-03-08T04:59:59Z"), ("America/New_York", "2026-11-01T03:59:59Z")] {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: zone)!
            let start = ISO8601DateFormatter().date(from: epoch)!.addingTimeInterval(0.98)
            let p = try root(), a = try ContinuousArchive(parent: p, dailyFolders: true, archiveStartDate: start, archiveCalendar: calendar, reserveBytes: 0)
            try a.appendPCM(zerosPCM(1))
            var frame: Int64 = 1
            for target: Int64 in [1, 4_320_001, 8_640_001, 12_960_001] {
                if target > frame { try a.skipPCMFrames(startFrame: frame, count: target - frame) }
                try a.appendPCM(zerosPCM(1)); frame = target + 1
                let expected = RecordingFolders.dayURL(root: p, date: start.addingTimeInterval(Double(target) / 50), calendar: calendar).lastPathComponent
                let active = files(p, ".wav.part")
                // A timeline segment boundary may already have sealed this frame.
                let urls = active + files(p, ".wav")
                XCTAssertTrue(urls.contains { $0.path.contains("/\(expected)/") })
            }
            try a.finish(complete: false, reason: "cancelled")
            XCTAssertEqual(files(p, ".wav").count, 5)
        }
    }
    func testFailedGapDoesNotAdvanceOrMaskIOFailure() throws {
        let a = try ContinuousArchive(parent: root(), reserveBytes: 0)
        try a.appendPCM(zerosPCM(1))
        let destination = a.directory.appendingPathComponent("pcm-00000000.wav")
        try Data([99]).write(to: destination)
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: 1, count: 1))
        XCTAssertEqual(a.pcmTimelineBytes, 640)
        XCTAssertEqual(a.missingPCMFrames, 0)
        XCTAssertThrowsError(try a.appendPCM(zerosPCM(1)))
        XCTAssertThrowsError(try a.finish(complete: true, reason: "io_error"))
        XCTAssertEqual(try manifest(a)["reason"] as? String, "io_error")
        XCTAssertEqual(try Data(contentsOf: destination), Data([99]))
    }
    func testGapsDoNotMaskLaterDiskFailure() throws {
        var available: Int64 = 100_000
        let a = try ContinuousArchive(parent: root(), reserveBytes: 100, spaceAvailable: { available })
        try a.appendCompressed(Array(repeating: 0, count: 80))
        try a.skipPCMFrames(startFrame: 0, count: 1)
        try a.appendPCM(zerosPCM(1))
        available = 100
        XCTAssertThrowsError(try a.appendPCM(zerosPCM(1)))
        XCTAssertThrowsError(try a.finish(complete: true, reason: "disk_space"))
        let m = try manifest(a)
        XCTAssertEqual(m["reason"] as? String, "disk_space")
        XCTAssertEqual(m["complete"] as? Bool, false)
        XCTAssertEqual(m["timelineCountsMatch"] as? Bool, true)
    }
    func testGapArithmeticOverflowAfterExistingTimelineIsRejected() throws {
        let a = try ContinuousArchive(parent: root(), reserveBytes: 0)
        let maximum = Int64.max / 640
        try a.skipPCMFrames(startFrame: 0, count: maximum)
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: maximum, count: 1))
        XCTAssertThrowsError(try a.appendPCM(zerosPCM(1)))
        XCTAssertEqual(a.missingPCMFrames, maximum)
        XCTAssertEqual(a.pcmTimelineBytes, maximum * 640)
        XCTAssertThrowsError(try a.setCaptureStartDate(Date()))
        try a.finish(complete: false, reason: "cancelled")
    }
    func testFinishJournalFailureOverridesAudioGapsReason() throws {
        let a = try ContinuousArchive(parent: root(), segmentSeconds: 1, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 2000))
        try a.skipPCMFrames(startFrame: 0, count: 50)
        // Raw is already sealed, so the failure occurs at the final journal record.
        try Data([10]).write(to: a.directory.appendingPathComponent("events.jsonl"), options: .atomic)
        XCTAssertThrowsError(try a.finish(complete: true, reason: "finished"))
        XCTAssertEqual(try manifest(a)["reason"] as? String, "io_error")
    }
    func testJournalReplacementRejectsGapAndDoesNotAdvance() throws {
        let a = try ContinuousArchive(parent: root(), reserveBytes: 0)
        let journal = a.directory.appendingPathComponent("events.jsonl")
        // Atomic replacement changes inode without deleting any unchecked path.
        try Data([10]).write(to: journal, options: .atomic)
        XCTAssertThrowsError(try a.skipPCMFrames(startFrame: 0, count: 1))
        XCTAssertEqual(a.missingPCMFrames, 0)
        XCTAssertEqual(a.pcmTimelineBytes, 0)
        XCTAssertThrowsError(try a.finish(complete: false, reason: "io_error"))
    }
}
