import XCTest
import KeeperCore

final class KeeperSleepWarningTests: XCTestCase {
    private let syntheticDeviceID="11111111-2222-4333-8444-555555555555"
    private func ready() -> KeeperEngine {
        var e = KeeperEngine(targetID:syntheticDeviceID)
        _ = e.handle(.start); _ = e.handle(.bluetoothReady)
        _ = e.handle(.candidate(id: syntheticDeviceID, name: "小豹AI翻译棒录音版\u{04}", services: KeeperEngine.services))
        _ = e.handle(.connected); _ = e.handle(.services(KeeperEngine.services))
        _ = e.handle(.characteristics(writer: true, notifier: true)); _ = e.handle(.subscribed)
        _ = e.handle(.writeSucceeded); _ = e.handle(.timer(.stage, now: 0))
        _ = e.handle(.writeSucceeded); _ = e.handle(.notification([0x0C,1], now: 0))
        return e
    }
    func testWarningBypassesRecentPeriodicSendAndUsesThreeSecondDeadline() {
        var e = ready()
        XCTAssertTrue(e.handle(.timer(.heartbeat, now: 10)).contains(.write([0x16])))
        _ = e.handle(.writeSucceeded); _ = e.handle(.notification([0x16,0], now: 11))
        let effects = e.handle(.notification([0x24,1], now: 12))
        XCTAssertTrue(effects.contains(.write([0x16])))
        XCTAssertTrue(effects.contains(.arm(.stage,3)))
        XCTAssertTrue(e.isConnected)
        XCTAssertEqual(e.phase, .awaitingHeartbeat)
    }
    func testWarningShortensInFlightDeadlineWithoutRepeatingWriteOrExtendingIt() {
        var e = ready()
        XCTAssertTrue(e.handle(.timer(.heartbeat, now: 10)).contains(.arm(.stage,10)))
        XCTAssertEqual(e.handle(.notification([0x24,1], now: 11)), [.cancel(.stage),.arm(.stage,3)])
        XCTAssertTrue(e.handle(.notification([0x24,1], now: 12)).isEmpty)
        XCTAssertTrue(e.handle(.notification([0x24,1], now: 13)).isEmpty)
        XCTAssertTrue(e.handle(.timer(.stage, now: 14)).contains(.disconnect))
        XCTAssertFalse(e.isConnected)
    }
    func testWarningCannotLengthenAlreadySoonerPeriodicDeadline() {
        var e = ready()
        _ = e.handle(.timer(.heartbeat, now: 10))
        XCTAssertTrue(e.handle(.notification([0x24,1], now: 18)).isEmpty)
        XCTAssertTrue(e.handle(.timer(.stage, now: 20)).contains(.disconnect))
    }
    func testOldSNReplyCannotConfirmReadLampKeepalive() {
        var e = ready()
        _ = e.handle(.timer(.heartbeat, now: 10)); _ = e.handle(.writeSucceeded)
        for packet: [UInt8] in [[0x0F,65,66],[0x0F],[0x0F,0xFF]] {
            XCTAssertTrue(e.handle(.notification(packet, now: 11)).isEmpty)
            XCTAssertEqual(e.phase, .awaitingHeartbeat)
        }
        XCTAssertTrue(e.handle(.notification([0x16,1], now: 12)).contains(.heartbeatConfirmed))
    }
    func testUnsolicitedReadLampReplyIsNotSavedForFutureKeepalive() {
        var e = ready()
        XCTAssertTrue(e.handle(.notification([0x16,1], now: 9)).isEmpty)
        _ = e.handle(.timer(.heartbeat, now: 10))
        XCTAssertFalse(e.handle(.writeSucceeded).contains(.heartbeatConfirmed))
        XCTAssertEqual(e.phase, .awaitingHeartbeat)
        XCTAssertTrue(e.handle(.notification([0x16,0], now: 11)).contains(.heartbeatConfirmed))
        XCTAssertTrue(e.handle(.notification([0x16,1], now: 12)).isEmpty)
        _ = e.handle(.timer(.heartbeat, now: 70))
        XCTAssertFalse(e.handle(.writeSucceeded).contains(.heartbeatConfirmed))
    }
    func testWarningRetainsACKRequirementWhenReplyAlreadyArrived() {
        var e = ready()
        _ = e.handle(.timer(.heartbeat, now: 10))
        XCTAssertTrue(e.handle(.notification([0x16,1], now: 11)).isEmpty)
        _ = e.handle(.notification([0x24,1], now: 12))
        XCTAssertEqual(e.phase, .awaitingHeartbeat)
        XCTAssertTrue(e.handle(.writeSucceeded).contains(.heartbeatConfirmed))
    }
    func testPanelOwnerRetainsExclusiveWarningHandling() {
        var e = ready(); _ = e.handle(.panelBegin)
        XCTAssertTrue(e.handle(.notification([0x24,1], now: 12)).isEmpty)
        XCTAssertEqual(e.phase, .panelBusy)
        XCTAssertTrue(e.isConnected)
        XCTAssertFalse(e.authorizes([0x16]))
    }
}
