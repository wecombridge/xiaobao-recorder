import XCTest
@testable import KeeperCore

final class RecordingStartPolicyTests:XCTestCase {
    private func check(_ connected:Bool=true,_ idle:Bool=true,_ restore:Bool=false,_ audio:Bool=true,_ folder:Bool=true)->RecordingStartPolicy.Block? {
        RecordingStartPolicy.blockReason(connected:connected,idle:idle,pendingRestore:restore,audioAvailable:audio,folderSelected:folder)
    }
    func testNormalUserStartDoesNotRequireDiagnosticQualificationOrVoiceCheckbox() {
        XCTAssertNil(check()) // No diagnostic results are an input to normal recording.
    }
    func testDisconnectedCannotStart() {XCTAssertEqual(check(false),.disconnected)}
    func testBusyCannotStart() {XCTAssertEqual(check(true,false),.busy)}
    func testUnrestoredSettingsCannotStart() {XCTAssertEqual(check(true,true,true),.pendingRestore)}
    func testUnavailableAudioCannotStart() {XCTAssertEqual(check(true,true,false,false),.audioUnavailable)}
    func testDefaultDestinationDoesNotRequireExplicitSelection() {XCTAssertNil(check(true,true,false,true,false))}
    func testAllCombinationsFailClosedExceptTheReadyCombination() {
        for connected in [false,true] {for idle in [false,true] {for restore in [false,true] {for audio in [false,true] {for folder in [false,true] {
            XCTAssertEqual(check(connected,idle,restore,audio,folder)==nil,connected && idle && !restore && audio)
        }}}}}
    }
}
