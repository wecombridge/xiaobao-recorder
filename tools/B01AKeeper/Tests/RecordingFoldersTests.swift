import Foundation
import XCTest
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

final class RecordingFoldersTests: XCTestCase {
    func testDefaultAndCalendarDays() throws {
        let root = RecordingFolders.defaultRoot(documents: URL(fileURLWithPath: "/Documents"))
        XCTAssertEqual(root.path, "/Documents/小豹录音棒")
        let date = ISO8601DateFormatter().date(from: "2026-12-01T20:00:00Z")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(RecordingFolders.dayURL(root: root, date: date, calendar: calendar).lastPathComponent, "2026-12-01")
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        XCTAssertEqual(RecordingFolders.dayURL(root: root, date: date, calendar: calendar).lastPathComponent, "2026-12-02")
    }
    func testDisplayedAudioDayUsesActualCaptureEpochAndLastWrittenFrame() {
        let root=URL(fileURLWithPath:"/Documents/小豹录音棒")
        let start=ISO8601DateFormatter().date(from:"2026-12-01T15:59:59Z")!
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(identifier:"Asia/Shanghai")!
        XCTAssertEqual(RecordingFolders.dayURL(root:root,captureStartDate:start,pcmBytes:0,calendar:calendar).lastPathComponent,"2026-12-01")
        XCTAssertEqual(RecordingFolders.dayURL(root:root,captureStartDate:start,pcmBytes:32000,calendar:calendar).lastPathComponent,"2026-12-01")
        XCTAssertEqual(RecordingFolders.dayURL(root:root,captureStartDate:start,pcmBytes:32002,calendar:calendar).lastPathComponent,"2026-12-02")
        XCTAssertEqual(RecordingFolders.dayURL(root:root,captureStartDate:start.addingTimeInterval(2),pcmBytes:0,calendar:calendar).lastPathComponent,"2026-12-02")
        XCTAssertEqual(RecordingFolders.dayURL(root:root,captureStartDate:start.addingTimeInterval(0.98),pcmBytes:642,calendar:calendar).lastPathComponent,"2026-12-02")
    }
    func testPrepareRootPreservesParentAndExistingPermissionsAndRejectsLinks() throws {
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let root = parent.appendingPathComponent("recordings")
        try RecordingFolders.prepareRoot(root: root)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: parent.path)[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: root.path)
        try RecordingFolders.prepareRoot(root: root)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o750)
        let link = parent.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertThrowsError(try RecordingFolders.prepareRoot(root: link))
        XCTAssertThrowsError(try RecordingFolders.prepareRoot(root: link.appendingPathComponent("nested")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("nested").path))
    }
}
