import XCTest
@testable import KeeperCore

final class RecordingPresentationTests:XCTestCase {
    func testIdleDoesNotSayRecordingOrSaved() {
        let value=RecordingPresentation(phase:.idle)
        XCTAssertEqual(value.status,"准备就绪");XCTAssertEqual(value.warning,"")
    }
    func testPreparationDoesNotImplyMicrophoneActive() {XCTAssertEqual(RecordingPresentation(phase:.preparing).status,"正在准备…")}
    func testAudioArrivalIsDifferentFromWaiting() {
        XCTAssertEqual(RecordingPresentation(phase:.waitingForAudio).status,"等待设备音频…")
        XCTAssertEqual(RecordingPresentation(phase:.recording).status,"正在录音")
    }
    func testSavingDoesNotClaimFinished() {XCTAssertEqual(RecordingPresentation(phase:.saving).status,"正在保存…")}
    func testCompleteIsSavedWithoutCertificationClaims() {
        let value=RecordingPresentation(phase:.saved)
        XCTAssertEqual(value.status,"已保存");XCTAssertEqual(value.warning,"")
    }
    func testIncompleteIsNotComplete() {
        let value=RecordingPresentation(phase:.incomplete)
        XCTAssertEqual(value.status,"录音未完整")
        XCTAssertTrue(value.warning.contains("保留"))
    }
    func testRemoteStopUncertaintyAlwaysRemainsVisibleEvenIfLocallySaved() {
        for phase in [RecordingPresentation.Phase.saved,.saving,.incomplete,.interrupted] {
            XCTAssertTrue(RecordingPresentation(phase:phase,remoteStopUnconfirmed:true).warning.contains("检查设备"))
        }
    }
    func testFailedStartDoesNotPretendToHaveRecordedAudio() {
        XCTAssertEqual(RecordingPresentation(phase:.failedToStart).status,"未能开始录音")
        XCTAssertFalse(RecordingPresentation(phase:.failedToStart).warning.isEmpty)
    }
    func testLateSessionFailureCannotDisappearBehindAnAlreadySealedFile() {
        let value=RecordingPresentation(phase:.saved,sessionFailed:true)
        XCTAssertNotEqual(value.status,"已保存")
        XCTAssertTrue(value.warning.contains("完整"))
        XCTAssertFalse(value.warning.isEmpty)
    }
    func testModeExitUncertaintyIsVisibleSeparatelyFromSavedFile() {
        XCTAssertTrue(RecordingPresentation(phase:.saved,modeExitUnconfirmed:true).warning.contains("退出"))
    }
    func testDeviceEndingItselfIsNotSilentlyDescribedAsContinuing() {
        XCTAssertTrue(RecordingPresentation(phase:.saved,deviceEnded:true).warning.contains("自行结束"))
    }
    func testInterruptedDoesNotSaySaved() {
        XCTAssertEqual(RecordingPresentation(phase:.interrupted).status,"录音已中断")
    }
}
