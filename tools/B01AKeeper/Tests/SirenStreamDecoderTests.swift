import XCTest
import Foundation
@testable import KeeperCore

private final class DecoderTestCapture:@unchecked Sendable {
    let lock=NSLock()
    var data=Data()
    var outcome:Result<SirenStreamDecoder.Statistics,SirenStreamDecoder.Failure>?
    func append(_ value:Data)->Bool {
        lock.lock();defer{lock.unlock()}
        guard data.count+value.count<2_000_000 else{return false}
        let first=data.isEmpty;data.append(value);return first
    }
    func result(_ value:Result<SirenStreamDecoder.Statistics,SirenStreamDecoder.Failure>) {
        lock.lock();defer{lock.unlock()};outcome=value
    }
}
final class SirenStreamDecoderTests:XCTestCase {
    func fixture(_ name:String) throws->[UInt8] {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        return Array(try Data(contentsOf:root.appendingPathComponent("Fixtures/SirenReference/\(name)")))
    }
    func testProducesPCMBeforeInputEOFAndMaintainsExactFrameRatio() throws {
        let frames=try fixture("power_not_good_en.g722"),capture=DecoderTestCapture()
        let first=expectation(description:"live PCM before EOF"),done=expectation(description:"decoder completed")
        let decoder=try SirenStreamDecoder(onPCM:{data in
            if capture.append(data){first.fulfill()};return true
        },onComplete:{result in capture.result(result);done.fulfill()})
        try decoder.start();try decoder.append(Array(frames.prefix(400)))
        wait(for:[first],timeout:4)
        try decoder.append(Array(frames.dropFirst(400)));decoder.finish()
        wait(for:[done],timeout:8)
        guard case let .success(stats)=capture.outcome else{return XCTFail("valid public prompt was rejected")}
        XCTAssertEqual(stats.compressedBytes,frames.count)
        XCTAssertEqual(stats.pcmBytes,frames.count/40*640)
        XCTAssertEqual(capture.data.count,stats.pcmBytes)
        XCTAssertTrue(capture.data.contains{$0 != 0})
        XCTAssertEqual(decoder.queuedInputBytes,0)
    }
    func testKnownProblemStreamIsNotReportedAsSuccess() throws {
        let frames=try fixture("checknetwork_en.g722"),done=expectation(description:"bad stream rejected")
        let capture=DecoderTestCapture()
        let decoder=try SirenStreamDecoder(onPCM:{_ in true},onComplete:{capture.result($0);done.fulfill()})
        try decoder.start();try decoder.append(frames);decoder.finish();wait(for:[done],timeout:8)
        guard case .failure = capture.outcome else{return XCTFail("diagnostic stream was accepted")}
    }
    func testInvalidFramesAndInputBudgetAreRejectedBeforeEnqueue() throws {
        let done=expectation(description:"cancel after validation"),capture=DecoderTestCapture()
        let decoder=try SirenStreamDecoder(maxQueuedInputBytes:40,onPCM:{_ in true},onComplete:{capture.result($0);done.fulfill()})
        try decoder.start()
        XCTAssertThrowsError(try decoder.append([1]))
        XCTAssertThrowsError(try decoder.append(Array(repeating:0,count:80)))
        XCTAssertEqual(decoder.queuedInputBytes,0)
        decoder.cancel();decoder.cancel();wait(for:[done],timeout:5)
        guard case .failure(.cancelled)=capture.outcome else{return XCTFail("cancellation lost")}
    }
    func testDownstreamBackpressureFailsInsteadOfAccumulatingPCM() throws {
        let frames=try fixture("power_not_good_en.g722"),done=expectation(description:"downstream stopped"),capture=DecoderTestCapture()
        let decoder=try SirenStreamDecoder(onPCM:{_ in false},onComplete:{capture.result($0);done.fulfill()})
        try decoder.start();try decoder.append(frames);decoder.finish();wait(for:[done],timeout:8)
        guard case .failure(.backpressure)=capture.outcome else{return XCTFail("unbounded downstream was allowed")}
    }
    func testAcceptedAppendCannotBeOvertakenByConcurrentFinish() throws {
        let frames=try fixture("power_not_good_en.g722"),capture=DecoderTestCapture()
        let admitted=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0),finishReturned=DispatchSemaphore(value:0)
        let appendReturned=DispatchSemaphore(value:0),done=expectation(description:"accepted tail decoded")
        let decoder=try SirenStreamDecoder(onPCM:{data in _=capture.append(data);return true},onComplete:{capture.result($0);done.fulfill()})
        decoder.inputAdmissionHook={admitted.signal();_=release.wait(timeout:.now()+3)}
        try decoder.start()
        DispatchQueue.global().async{defer{appendReturned.signal()};try? decoder.append(frames)}
        XCTAssertEqual(admitted.wait(timeout:.now()+2),.success)
        DispatchQueue.global().async{decoder.finish();finishReturned.signal()}
        // Old implementation queues EOF here ahead of an already accepted append.
        _=finishReturned.wait(timeout:.now()+0.1)
        release.signal()
        XCTAssertEqual(appendReturned.wait(timeout:.now()+2),.success)
        withExtendedLifetime(decoder){wait(for:[done],timeout:8)}
        guard case let .success(stats)=capture.outcome else{return XCTFail("EOF overtook an accepted audio block")}
        XCTAssertEqual(stats.compressedBytes,frames.count)
        XCTAssertEqual(stats.pcmBytes,frames.count/40*640)
    }
    func testCannotAppendBeforeStartOrAfterFinishOrStartTwice() throws {
        let frames=try fixture("power_not_good_en.g722"),done=expectation(description:"single completion")
        let decoder=try SirenStreamDecoder(onPCM:{_ in true},onComplete:{_ in done.fulfill()})
        XCTAssertThrowsError(try decoder.append(Array(frames.prefix(40))))
        try decoder.start();XCTAssertThrowsError(try decoder.start())
        try decoder.append(frames);decoder.finish();decoder.finish()
        XCTAssertThrowsError(try decoder.append(Array(frames.prefix(40))))
        wait(for:[done],timeout:8)
    }
}
