import Foundation
#if !READONLY_BLUETOOTH_PROBE_STANDALONE
import XCTest
@testable import KeeperCore
#endif

enum ReadOnlyBluetoothProbeChecks {
    enum Failure:Error {case assertion(String)}
    static func run() throws {
        func require(_ value:Bool,_ message:String) throws {if !value {throw Failure.assertion(message)}}
        for args in [[],["--smoke-test"],["--hardware-test"],["--tab","recording"],["--authorized-audio-test"]] {
            try require(try ReadOnlyBluetoothProbeRequest.parse(args)==nil,"unrelated launch must remain untouched")
        }
        try require(try ReadOnlyBluetoothProbeRequest.parse(["--readonly-bluetooth-probe"])?.seconds==12,"explicit marker defaults to 12 seconds")
        for seconds in [5,12,20] {
            for args in [["--readonly-bluetooth-probe","--bluetooth-probe-seconds",String(seconds)],
                         ["--bluetooth-probe-seconds",String(seconds),"--readonly-bluetooth-probe"]] {
                try require(try ReadOnlyBluetoothProbeRequest.parse(args)?.seconds==seconds,"valid explicit bounded request")
            }
        }
        let malformed:[[String]]=[
            ["--bluetooth-probe-seconds","12"],
            ["--readonly-bluetooth-probe","--readonly-bluetooth-probe"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","4"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","21"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","-5"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","+5"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","05"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","5.0"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","nan"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","999999999999999999999999"],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds",""],
            ["--readonly-bluetooth-probe","--bluetooth-probe-seconds","12","--bluetooth-probe-seconds","12"],
            ["--readonly-bluetooth-probe","--unknown"],
            ["--readonly-bluetooth-probe","--smoke-test"],
            ["--readonly-bluetooth-probe","--hardware-test"],
            ["--readonly-bluetooth-probe","--authorized-audio-test"],
            ["--readonly-bluetooth-probe","--audio-test-consent=record-current-window"],
            ["--readonly-bluetooth-probe","--audio-test-folder","/tmp"],
            ["--readonly-bluetooth-probe=true"],
            ["--readonly-bluetooth-probe-unknown"],
            ["--bluetooth-probe-seconds=12"],
            ["--readonly-bluetooth-probe","extra"]
        ]
        for args in malformed {
            do {_=try ReadOnlyBluetoothProbeRequest.parse(args)}
            catch {continue}
            throw Failure.assertion("malformed related request must reject")
        }
    }
}
#if !READONLY_BLUETOOTH_PROBE_STANDALONE
final class ReadOnlyBluetoothProbeRequestTests:XCTestCase {
    func testExplicitReadOnlyMarkerBoundsAndNoFallback() throws {try ReadOnlyBluetoothProbeChecks.run()}
}
#endif
