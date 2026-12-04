import XCTest
@testable import KeeperCore

final class KeeperCoreTests: XCTestCase {
    private let syntheticDeviceID="11111111-2222-4333-8444-555555555555"
    let services: Set<String> = ["FF00", "FF10", "FEF5"]
    let deviceName = "小豹AI翻译棒录音版\u{04}"
    func candidate(_ engine: inout KeeperEngine) -> [KeeperEffect] {
        engine.handle(.candidate(id: syntheticDeviceID, name: deviceName, services: services))
    }
    func subscribed() -> KeeperEngine {
        var e = KeeperEngine(targetID:syntheticDeviceID)
        _ = e.handle(.start); _ = e.handle(.bluetoothReady)
        _ = candidate(&e); _ = e.handle(.connected)
        _ = e.handle(.services(services)); _ = e.handle(.characteristics(writer: true, notifier: true))
        _ = e.handle(.subscribed)
        return e
    }
    func binding() -> KeeperEngine {
        var e = subscribed()
        _ = e.handle(.writeSucceeded); _ = e.handle(.timer(.stage, now: 0))
        return e
    }
    func ready() -> KeeperEngine {
        var e = binding()
        _ = e.handle(.writeSucceeded); _ = e.handle(.notification([12,1], now: 0))
        return e
    }
    func testDefaultAndIgnoredLateEvents() {
        var e = KeeperEngine(targetID:syntheticDeviceID)
        XCTAssertEqual(e.phase, .stopped)
        for event in [KeeperEvent.connected, .subscribed, .writeSucceeded, .writeFailed,
                      .notification([], now: 0), .disconnected, .failedToConnect,
                      .timer(.heartbeat, now: 0), .timer(.retry, now: 0), .timer(.stage, now: 0), .wake] {
            XCTAssertTrue(e.handle(event).isEmpty)
        }
        XCTAssertFalse(e.isRunning)
    }
    func testStartRequiresBluetoothAndIsIdempotent() {
        var e = KeeperEngine(targetID:syntheticDeviceID)
        XCTAssertTrue(e.handle(.start).contains(.requestBluetooth))
        XCTAssertEqual(e.phase, .waitingBluetooth)
        XCTAssertTrue(e.handle(.start).isEmpty)
        XCTAssertTrue(e.handle(.bluetoothReady).contains(.scan))
        XCTAssertEqual(e.phase, .scanning)
        XCTAssertTrue(e.handle(.bluetoothReady).isEmpty)
    }
    func testStrictCandidateIdentity() {
        for bad in [KeeperEvent.candidate(id: "other", name: deviceName, services: services),
                    .candidate(id: syntheticDeviceID, name: "小豹AI翻译棒录音版04", services: services),
                    .candidate(id: syntheticDeviceID, name: "other\u{04}", services: services)] {
            var e = KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady)
            XCTAssertTrue(e.handle(bad).isEmpty); XCTAssertEqual(e.phase, .scanning)
        }
        for missing in services {
            var e = KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady)
            XCTAssertTrue(e.handle(.candidate(id: syntheticDeviceID, name: deviceName, services: services.subtracting([missing]))).isEmpty)
        }
        var e = KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady)
        XCTAssertTrue(candidate(&e).contains(.connect)); XCTAssertEqual(e.phase, .connecting)
        XCTAssertTrue(candidate(&e).isEmpty)
    }
    func testConnectionDiscoveryAndSubscription() {
        var e = KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady); _ = candidate(&e)
        XCTAssertTrue(e.handle(.connected).contains(.discoverServices))
        XCTAssertTrue(e.handle(.services(services)).contains(.discoverCommands))
        XCTAssertTrue(e.handle(.characteristics(writer: true, notifier: true)).contains(.subscribe))
        XCTAssertTrue(e.handle(.subscribed).contains(.write(KeeperEngine.initialize)))
        XCTAssertTrue(e.authorizes(KeeperEngine.initialize)); XCTAssertFalse(e.authorizes([20,1]))
        XCTAssertTrue(e.handle(.subscribed).isEmpty)
    }
    func testServiceMismatchAndMissingPropertiesStop() {
        var a = KeeperEngine(targetID:syntheticDeviceID); _ = a.handle(.start); _ = a.handle(.bluetoothReady); _ = candidate(&a); _ = a.handle(.connected)
        XCTAssertTrue(a.handle(.services(["FF00"])).contains(.disconnect)); XCTAssertEqual(a.phase, .failed)
        for flags in [(false,true), (true,false), (false,false)] {
            var e = KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady); _ = candidate(&e); _ = e.handle(.connected); _ = e.handle(.services(services))
            _ = e.handle(.characteristics(writer: flags.0, notifier: flags.1)); XCTAssertEqual(e.phase, .failed)
        }
    }
    func testInitializationAndBindingOrder() {
        var e = subscribed()
        XCTAssertEqual(e.phase, .writingInit)
        XCTAssertEqual(e.handle(.writeSucceeded), [.cancel(.stage), .arm(.stage, 0.15)])
        XCTAssertEqual(e.phase, .waitingBind)
        XCTAssertTrue(e.handle(.timer(.stage, now: 1)).contains(.write(KeeperEngine.binding)))
        XCTAssertTrue(e.authorizes(KeeperEngine.binding)); XCTAssertFalse(e.authorizes([15]))
        XCTAssertEqual(KeeperEngine.binding.count,18); XCTAssertEqual(KeeperEngine.binding.last,0)
    }
    func testBindingReplyBeforeACK() {
        var e = binding()
        XCTAssertFalse(e.handle(.notification([12,1],now: 0)).contains(.arm(.heartbeat,3)))
        XCTAssertEqual(e.phase,.writingBind)
        XCTAssertTrue(e.handle(.writeSucceeded).contains(.arm(.heartbeat,3)))
        XCTAssertEqual(e.phase,.ready)
    }
    func testBindingACKBeforeReply() {
        var e = binding(); _ = e.handle(.writeSucceeded)
        XCTAssertEqual(e.phase,.awaitingBinding)
        XCTAssertTrue(e.handle(.notification([12,1],now: 0)).contains(.arm(.heartbeat,3)))
        XCTAssertEqual(e.phase,.ready)
        XCTAssertTrue(e.handle(.notification([12,1],now: 0)).isEmpty)
    }
    func testBindingRejectUnknownMalformedAreLatched() {
        for packet: [UInt8] in [[12,2],[12,0],[12,9],[12],[12,1,0]] {
            var e = binding()
            XCTAssertTrue(e.handle(.notification(packet,now: 0)).contains(.disconnect))
            XCTAssertEqual(e.phase,.failed); XCTAssertFalse(e.isRunning)
            for event in [KeeperEvent.disconnected,.bluetoothReady,.timer(.retry,now: 100),.writeSucceeded] {
                XCTAssertTrue(e.handle(event).isEmpty)
            }
        }
    }
    func testHeartbeatACKAndResponseBothRequired() {
        for replyFirst in [true,false] {
            var e = ready()
            XCTAssertTrue(e.handle(.timer(.heartbeat,now: 3)).contains(.write([0x16])))
            XCTAssertTrue(e.authorizes([0x16])); XCTAssertFalse(e.authorizes([0x0F]))
            XCTAssertFalse(e.authorizes(KeeperEngine.binding))
            let first: KeeperEvent = replyFirst ? .notification([0x16,0],now: 4) : .writeSucceeded
            let second: KeeperEvent = replyFirst ? .writeSucceeded : .notification([0x16,1],now: 4)
            XCTAssertFalse(e.handle(first).contains(.heartbeatConfirmed))
            XCTAssertEqual(e.phase,.awaitingHeartbeat)
            let effects=e.handle(second)
            XCTAssertTrue(effects.contains(.heartbeatConfirmed)); XCTAssertTrue(effects.contains(.arm(.heartbeat,60)))
            XCTAssertEqual(e.phase,.ready)
            XCTAssertTrue(e.handle(.notification([0x16,1],now: 5)).isEmpty)
        }
    }
    func testWarningAndTimerCoalesceWithoutThrottlingEmergencyRenewal() {
        var e = ready()
        XCTAssertTrue(e.handle(.notification([36,1],now: 1)).contains(.write([0x16])))
        XCTAssertTrue(e.handle(.notification([36,1],now: 1)).isEmpty)
        XCTAssertTrue(e.handle(.timer(.heartbeat,now: 1)).isEmpty)
        _ = e.handle(.writeSucceeded); _ = e.handle(.notification([0x16,1],now: 2))
        XCTAssertTrue(e.handle(.notification([36,1],now: 5)).contains(.write([0x16])))
        XCTAssertTrue(e.handle(.notification([36],now: 20)).isEmpty)
        XCTAssertTrue(e.handle(.notification([36,0],now: 20)).isEmpty)
        XCTAssertTrue(e.handle(.notification([36,1],now: 20)).isEmpty)
    }
    func testMalformedHeartbeatReconnectsWithoutLoggingPayload() {
        for packet: [UInt8] in [[0x16],[0x16,2],[0x16,255],[0x16,0,1],Array(repeating:0x16,count:70)] {
            var e=ready(); _ = e.handle(.timer(.heartbeat,now: 3))
            let effects=e.handle(.notification(packet,now: 4))
            XCTAssertEqual(e.phase,.disconnecting); XCTAssertTrue(effects.contains(.disconnect))
        }
        var e=ready()
        XCTAssertTrue(e.handle(.notification([],now: 0)).isEmpty)
        XCTAssertTrue(e.handle(.notification([24,1],now: 0)).isEmpty)
    }
    func testHeartbeatTimeoutAndDisconnectBarrier() {
        var e=ready(); _ = e.handle(.timer(.heartbeat,now: 3))
        XCTAssertTrue(e.handle(.timer(.stage,now: 14)).contains(.disconnect))
        XCTAssertEqual(e.phase,.disconnecting)
        XCTAssertFalse(e.handle(.timer(.retry,now: 15)).contains(.scan))
        XCTAssertTrue(e.handle(.disconnected).contains(.arm(.retry,3)))
        XCTAssertEqual(e.phase,.retryWaiting)
        XCTAssertTrue(e.handle(.timer(.retry,now: 18)).contains(.scan))
    }
    func testDisconnectCleanupTimeoutIsFatal() {
        var e=ready(); _ = e.handle(.writeFailed)
        _ = e.handle(.timer(.stage,now: 10))
        XCTAssertEqual(e.phase,.failed)
    }
    func testScanBackoffBoundedAndResetAfterSuccessfulHeartbeat() {
        var e=KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady)
        for delay in [3.0,6,12,24,30,30,30] {
            XCTAssertTrue(e.handle(.timer(.stage,now: 0)).contains(.arm(.retry,delay)))
            _ = e.handle(.timer(.retry,now: 100))
        }
        e=ready(); _ = e.handle(.timer(.heartbeat,now: 3)); _ = e.handle(.writeSucceeded); _ = e.handle(.notification([0x16,1],now: 4))
        XCTAssertTrue(e.handle(.disconnected).contains(.arm(.retry,3)))
    }
    func testStageTimeoutsAndFailureEvents() {
        var initial=KeeperEngine(targetID:syntheticDeviceID); _ = initial.handle(.start); _ = initial.handle(.bluetoothReady); _ = candidate(&initial)
        var discovered=initial; _ = discovered.handle(.connected)
        var chars=discovered; _ = chars.handle(.services(services))
        var subscription=chars; _ = subscription.handle(.characteristics(writer:true,notifier:true))
        for var e in [initial,discovered,chars,subscription,subscribed(),binding()] {
            XCTAssertTrue(e.handle(.timer(.stage,now:100)).contains(.disconnect)); XCTAssertEqual(e.phase,.disconnecting)
        }
        var e=initial
        XCTAssertTrue(e.handle(.failedToConnect).contains(.arm(.retry,3)))
        e=ready(); XCTAssertTrue(e.handle(.notificationFailed).contains(.disconnect))
    }
    func testStopAtEveryPhaseRejectsAllLateCallbacks() {
        var states=[KeeperEngine(targetID:syntheticDeviceID),subscribed(),binding(),ready()]
        var scan=KeeperEngine(targetID:syntheticDeviceID); _ = scan.handle(.start); _ = scan.handle(.bluetoothReady); states.append(scan)
        var connect=scan; _ = candidate(&connect); states.append(connect)
        for var e in states {
            let effects=e.handle(.stop)
            XCTAssertTrue(effects.contains(.cancelAll)); XCTAssertTrue(effects.contains(.disconnect)); XCTAssertEqual(e.phase,.stopped)
            for event in [KeeperEvent.connected,.subscribed,.writeSucceeded,.writeFailed,.notification([12,1],now:1),.disconnected,.timer(.retry,now:1),.bluetoothReady] {
                XCTAssertTrue(e.handle(event).isEmpty)
            }
            XCTAssertFalse(e.authorizes([0x16])); XCTAssertFalse(e.authorizes([15])); XCTAssertFalse(e.authorizes(KeeperEngine.initialize))
        }
    }
    func testCancelledPendingConnectIsTerminalBarrier() {
        var e=KeeperEngine(targetID:syntheticDeviceID); _ = e.handle(.start); _ = e.handle(.bluetoothReady); _ = candidate(&e)
        _ = e.handle(.timer(.stage,now: 20))
        XCTAssertEqual(e.phase,.disconnecting)
        XCTAssertTrue(e.handle(.failedToConnect).contains(.arm(.retry,3)))
        XCTAssertEqual(e.phase,.retryWaiting)
    }
    func testResumeWaitsForOldConnectionInsteadOfStopping() {
        var e=ready(); _ = e.handle(.bluetoothUnavailable); _ = e.handle(.bluetoothReady)
        let effects=e.handle(.cleanupBeforeResume)
        XCTAssertTrue(effects.contains(.disconnect)); XCTAssertEqual(e.phase,.disconnecting)
        _ = e.handle(.disconnected)
        XCTAssertEqual(e.phase,.retryWaiting)
        XCTAssertTrue(e.handle(.timer(.retry,now: 100)).contains(.scan))
        _ = e.handle(.stop)
        XCTAssertTrue(e.handle(.cleanupBeforeResume).isEmpty)
    }
    func testRestartGateConsumesOnceAndStopCancels() {
        var gate=KeeperRestartGate()
        XCTAssertFalse(gate.consume())
        gate.request(); gate.request()
        XCTAssertTrue(gate.consume()); XCTAssertFalse(gate.consume())
        gate.request(); gate.cancel()
        XCTAssertFalse(gate.consume())
    }
    func testBluetoothAndMacSleepResume() {
        var e=ready()
        XCTAssertTrue(e.handle(.bluetoothUnavailable).contains(.cancelAll)); XCTAssertEqual(e.phase,.waitingBluetooth)
        XCTAssertTrue(e.handle(.disconnected).isEmpty)
        XCTAssertTrue(e.handle(.bluetoothReady).contains(.scan))
        XCTAssertTrue(e.handle(.sleep).contains(.disconnect)); XCTAssertEqual(e.phase,.suspended)
        XCTAssertTrue(e.handle(.bluetoothReady).isEmpty)
        XCTAssertTrue(e.handle(.bluetoothUnavailable).isEmpty)
        XCTAssertEqual(e.phase,.suspended)
        XCTAssertTrue(e.handle(.wake).contains(.requestBluetooth))
        XCTAssertEqual(e.phase,.waitingBluetooth)
        XCTAssertTrue(e.handle(.bluetoothReady).contains(.scan))
    }
}
