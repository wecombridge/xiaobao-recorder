import XCTest
import KeeperCore

final class KeeperPanelTests: XCTestCase {
    private let syntheticDeviceID="11111111-2222-4333-8444-555555555555"
    private func ready() -> KeeperEngine {
        var e=KeeperEngine(targetID:syntheticDeviceID)
        _=e.handle(.start); _=e.handle(.bluetoothReady)
        _=e.handle(.candidate(id:syntheticDeviceID,name:"小豹AI翻译棒录音版\u{04}",services:KeeperEngine.services))
        _=e.handle(.connected); _=e.handle(.services(KeeperEngine.services))
        _=e.handle(.characteristics(writer:true,notifier:true)); _=e.handle(.subscribed)
        _=e.handle(.writeSucceeded); _=e.handle(.timer(.stage,now:1))
        _=e.handle(.writeSucceeded); _=e.handle(.notification([0x0C,1],now:2))
        return e
    }
    func testPanelEndCannotLoseRateLimitedHeartbeatTimer() {
        var e=ready(); _=e.handle(.timer(.heartbeat,now:3))
        _=e.handle(.writeSucceeded); _=e.handle(.notification([0x16,1],now:4))
        _=e.handle(.panelBegin); _=e.handle(.panelEnd)
        XCTAssertEqual(e.handle(.timer(.heartbeat,now:7)),[.arm(.heartbeat,6)])
        XCTAssertTrue(e.handle(.timer(.heartbeat,now:13)).contains(.write([0x16])))
    }
    func testPanelLeasePausesHeartbeatButRetainsConnection() {
        var e=ready()
        XCTAssertEqual(e.phase,.ready)
        XCTAssertTrue(e.handle(.panelBegin).contains(.cancel(.heartbeat)))
        XCTAssertEqual(e.phase,.panelBusy); XCTAssertTrue(e.isConnected)
        XCTAssertFalse(e.authorizes([0x16]))
        XCTAssertTrue(e.handle(.timer(.heartbeat,now:10)).isEmpty)
        XCTAssertTrue(e.handle(.notification([0x24,1],now:11)).isEmpty)
        XCTAssertTrue(e.handle(.panelEnd).contains(.arm(.heartbeat,3)))
        XCTAssertEqual(e.phase,.ready)
    }
    func testPanelCannotStartDuringHeartbeatOrHandshake() {
        var e=ready(); _=e.handle(.timer(.heartbeat,now:5))
        XCTAssertEqual(e.phase,.awaitingHeartbeat)
        XCTAssertTrue(e.handle(.panelBegin).isEmpty)
        var stopped=KeeperEngine(targetID:syntheticDeviceID); XCTAssertTrue(stopped.handle(.panelBegin).isEmpty)
        _=stopped.handle(.start); XCTAssertTrue(stopped.handle(.panelBegin).isEmpty)
    }
    func testPanelTimeoutRequiresDisconnectBarrier() {
        var e=ready(); _=e.handle(.panelBegin)
        let fx=e.handle(.panelFailed)
        XCTAssertEqual(e.phase,.disconnecting); XCTAssertTrue(fx.contains(.disconnect))
        XCTAssertTrue(e.handle(.panelEnd).isEmpty)
        XCTAssertFalse(e.isConnected)
        _=e.handle(.disconnected); XCTAssertEqual(e.phase,.retryWaiting)
    }
    func testStopCancelsPanelAndLateCompletionCannotResume() {
        var e=ready(); _=e.handle(.panelBegin); _=e.handle(.stop)
        XCTAssertFalse(e.isRunning)
        XCTAssertTrue(e.handle(.panelEnd).isEmpty)
        XCTAssertTrue(e.handle(.panelFailed).isEmpty)
        XCTAssertTrue(e.handle(.notification([0x16,1],now:5)).isEmpty)
    }
    func testExplicitRenameKeepsPinnedIdentityAndProtocolSuffix() {
        var e=KeeperEngine(targetID:syntheticDeviceID); e.approveName("小豹测试")
        _=e.handle(.start); _=e.handle(.bluetoothReady)
        XCTAssertTrue(e.handle(.candidate(id:"OTHER",name:"小豹测试\u{04}",services:KeeperEngine.services)).isEmpty)
        XCTAssertTrue(e.handle(.candidate(id:syntheticDeviceID,name:"小豹测试",services:KeeperEngine.services)).isEmpty)
        XCTAssertTrue(e.handle(.candidate(id:syntheticDeviceID,name:"小豹测试\u{04}",services:KeeperEngine.services)).contains(.connect))
    }
    func testInvalidApprovedNameCannotRelaxIdentityFilter() {
        for name in ["", "test\n",String(repeating:"豹",count:20)] {
            var e=KeeperEngine(targetID:syntheticDeviceID); e.approveName(name)
            _=e.handle(.start); _=e.handle(.bluetoothReady)
            XCTAssertTrue(e.handle(.candidate(id:syntheticDeviceID,name:name+"\u{04}",services:KeeperEngine.services)).isEmpty)
        }
    }
}
