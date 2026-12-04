import Foundation
#if !AUDIO_PROBE_STANDALONE
import XCTest
@testable import KeeperCore
#endif

private enum ProbeAssertion:Error {case failed(String)}
private func require(_ condition:@autoclosure() throws ->Bool,_ name:String) throws {
    if try !condition(){throw ProbeAssertion.failed(name)}
}
private let validProbeArgs=["--authorized-audio-test","--audio-test-consent=record-current-window","--audio-test-folder","/private/tmp/private-probe","--audio-test-report","/private/tmp/private-probe/report.json"]
private func checkProbeRequests() throws {
    try require(try AudioProbeRequest.parse([])==nil,"ordinary launch must not arm")
    try require(try AudioProbeRequest.parse(["--smoke-test","--tab","recording"])==nil,"unrelated normal flags")
    let request=try AudioProbeRequest.parse(validProbeArgs)
    try require(request != nil,"complete consent must parse")
    try require(request?.seconds==30 && request?.segmentSeconds==60,"safe defaults")
    try require(request?.folderPath=="/private/tmp/private-probe","folder preserved")
    try require(request?.reportPath=="/private/tmp/private-probe/report.json","report preserved")
    for seconds in [30,180] {
        for segment in [60,300,600] {
            let value=try AudioProbeRequest.parse(validProbeArgs+["--audio-test-seconds",String(seconds),"--audio-test-segment-seconds",String(segment)])
            try require(value?.seconds==seconds && value?.segmentSeconds==segment,"inclusive bounds")
        }
    }
    let watchdog=validProbeArgs.map{$0=="--audio-test-consent=record-current-window" ? "--audio-test-consent=record-15-minutes":$0}
    let fifteen=try AudioProbeRequest.parse(watchdog+["--audio-test-seconds","900","--audio-test-segment-seconds","600"])
    try require(fifteen?.seconds==900 && fifteen?.segmentSeconds==600,"explicit fifteen-minute consent only")
    for args in [watchdog,watchdog+["--audio-test-seconds","180"],watchdog+["--audio-test-seconds","899"],watchdog+["--audio-test-seconds","901"],validProbeArgs+["--audio-test-seconds","900"],watchdog+["--audio-test-seconds","900","--audio-test-consent=record-current-window"],Array(watchdog.dropFirst())+["--audio-test-seconds","900"]] {
        do{_=try AudioProbeRequest.parse(args);throw ProbeAssertion.failed("fifteen-minute scope expanded without exact consent")}catch is AudioProbeRequest.Failure{continue}
    }
    let rejected:[[String]]=[
        ["--authorized-audio-test"],Array(validProbeArgs.dropFirst()),
        validProbeArgs.filter{!$0.hasPrefix("--audio-test-consent")},
        validProbeArgs.map{$0.hasPrefix("--audio-test-consent") ? "--audio-test-consent=wrong":$0},
        validProbeArgs+["--authorized-audio-test"],validProbeArgs+["--audio-test-unknown"],
        validProbeArgs+["--audio-test-seconds"],validProbeArgs+["--audio-test-seconds","29"],
        validProbeArgs+["--audio-test-seconds","181"],validProbeArgs+["--audio-test-seconds","+30"],
        validProbeArgs+["--audio-test-seconds","030"],validProbeArgs+["--audio-test-seconds","30.0"],
        validProbeArgs+["--audio-test-seconds","999999999999999999999999"],
        validProbeArgs+["--audio-test-segment-seconds","120"],
        validProbeArgs+["--audio-test-folder","/tmp/other"],
        validProbeArgs+["--audio-test-report","/tmp/other.json"],
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "relative":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe/report.json" ? "relative.json":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe/report.json" ? "/tmp/report.txt":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "/tmp/../unsafe":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "/tmp/x\u{0}y":$0},
        validProbeArgs+["--hardware-test"],validProbeArgs+["--smoke-test"],
        ["--audio-test-consent=record-current-window"],
        validProbeArgs+["--audio-test-consent=record-current-window"],
        validProbeArgs+["--audio-test-seconds",""],
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "//tmp/probe":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "/tmp/./probe":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe" ? "/tmp/"+String(repeating:"a",count:4096):$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe/report.json" ? "/tmp/.json":$0},
        validProbeArgs.map{$0=="/private/tmp/private-probe/report.json" ? "/tmp/report\n.json":$0}
    ]
    for (index,args) in rejected.enumerated(){
        do {_=try AudioProbeRequest.parse(args)}catch{continue}
        throw ProbeAssertion.failed("malformed request accepted \(index)")
    }
}
#if AUDIO_PROBE_STANDALONE
@main struct ProbeRequestStandalone {
    static func main() {
        do {try checkProbeRequests();print("AUDIO_PROBE_REQUEST_TESTS_PASSED")}
        catch {print("AUDIO_PROBE_REQUEST_TESTS_FAILED \(error)");exit(1)}
    }
}
#else
final class AudioProbeRequestTests:XCTestCase {
    func testConsentDefaultsBoundsAndMalformedRequests() throws {try checkProbeRequests()}
}
#endif
