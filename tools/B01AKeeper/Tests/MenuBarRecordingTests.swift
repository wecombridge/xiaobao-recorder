import XCTest
@testable import KeeperCore

final class MenuBarRecordingTests: XCTestCase {
    func testMicrophoneIndicatorOnlyLightsAfterStartIsAccepted() {
        XCTAssertFalse(RecordingPresentation(phase: .preparing).menuBarIsRecording)
        XCTAssertTrue(RecordingPresentation(phase: .waitingForAudio).menuBarIsRecording)
        XCTAssertTrue(RecordingPresentation(phase: .recording).menuBarIsRecording)
        XCTAssertFalse(RecordingPresentation(phase: .saving).menuBarIsRecording)
    }

    func testStatusIconDistinguishesSavingAndInterruption() {
        XCTAssertEqual(RecordingPresentation(phase: .saving).menuBarSymbol, "arrow.down.circle")
        for phase in [RecordingPresentation.Phase.interrupted, .incomplete, .failedToStart] {
            XCTAssertEqual(RecordingPresentation(phase: phase).menuBarSymbol, "exclamationmark.triangle")
        }
        XCTAssertEqual(RecordingPresentation(phase: .saved).menuBarSymbol, "mic")
    }
}
