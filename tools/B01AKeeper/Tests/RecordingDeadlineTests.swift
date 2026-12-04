import XCTest
import KeeperCore
final class RecordingDeadlineTests:XCTestCase {
    func testDelayedACKCannotExtendStartDeadline() {
        var d=RecordingDeadline()
        XCTAssertEqual(d.start(now:100),5)
        XCTAssertNil(d.start(now:104))
        XCTAssertEqual(d.remaining(now:104),1)
        XCTAssertEqual(d.remaining(now:108),0)
    }
    func testEarliestAudioEventAndStartSubmissionShareOneWindow() {
        var d=RecordingDeadline();XCTAssertEqual(d.start(now:30),5)
        XCTAssertNil(d.start(now:31));XCTAssertEqual(d.remaining(now:32),3)
    }
    func testCancelThenNewSessionAndInvalidTimes() {
        var d=RecordingDeadline()
        XCTAssertNil(d.start(now:Double.nan));XCTAssertNil(d.start(now:-1))
        XCTAssertNil(d.remaining(now:0));_=d.start(now:5);d.cancel()
        XCTAssertNil(d.remaining(now:8));XCTAssertEqual(d.start(now:20),5)
    }
}
