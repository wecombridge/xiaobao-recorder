import Foundation
import XCTest
@testable import KeeperCore

private final class PipelineCapture: @unchecked Sendable {
    let condition = NSCondition()
    var completion: ContinuousRecordingPipeline.Completion?
    var completions = 0
    func changed() { condition.lock(); condition.broadcast(); condition.unlock() }
    func ended(_ value: ContinuousRecordingPipeline.Completion) {
        condition.lock(); completion = value; completions += 1; condition.broadcast(); condition.unlock()
    }
    func waitPCM(_ pipeline: ContinuousRecordingPipeline, _ bytes: Int64) throws {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(8)
        while pipeline.progress.pcmBytes < bytes && completion == nil {
            guard condition.wait(until: deadline) else { throw PipelineTestError.timeout }
        }
        guard pipeline.progress.pcmBytes >= bytes else { throw PipelineTestError.timeout }
    }
    func waitEnd() throws -> ContinuousRecordingPipeline.Completion {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(15)
        while completion == nil {
            guard condition.wait(until: deadline) else { throw PipelineTestError.timeout }
        }
        return completion!
    }
}
private enum PipelineTestError: Error { case timeout, unsafeCleanup }

final class ContinuousRecordingPipelineTests: XCTestCase {
    private func fixture(_ name: String = "power_not_good_en.g722") throws -> [UInt8] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return Array(try Data(contentsOf: root.appendingPathComponent("Fixtures/SirenReference/" + name)))
    }
    private func reference(_ name:String="power_not_good_en.s16le")throws->Data {
        try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/SirenReference/"+name))
    }
    private func assertReference(_ actual:Data,_ expected:Data,file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(actual.count,expected.count,file:file,line:line)
        guard actual.count==expected.count,actual.count%2==0 else{return}
        let a=Array(actual),b=Array(expected)
        var error=0
        for offset in stride(from:0,to:a.count,by:2) {
            let actualSample=Int16(bitPattern:UInt16(a[offset]) | (UInt16(a[offset+1]) << 8))
            let expectedSample=Int16(bitPattern:UInt16(b[offset]) | (UInt16(b[offset+1]) << 8))
            error=max(error,abs(Int(actualSample)-Int(expectedSample)))
        }
        XCTAssertLessThanOrEqual(error,1,"independent reference maximum PCM error",file:file,line:line)
    }
    private func temporary(_ body: (URL) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("pipeline-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let owned = parent.standardizedFileURL.resolvingSymlinksInPath()
        defer {
            // Only this test's newly-created private directory may be removed.
            let actual = parent.standardizedFileURL.resolvingSymlinksInPath()
            if actual == owned && actual.deletingLastPathComponent() == FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath() && actual.lastPathComponent.hasPrefix("pipeline-tests-") {
                try? FileManager.default.removeItem(at: actual)
            }
        }
        try body(parent)
    }
    func testUnconfirmedTransportIsNotInventedBluetoothDisconnection()throws {
        try temporary{parent in
            let c=PipelineCapture();let p=try ContinuousRecordingPipeline(parent:parent,onProgress:{_ in},onComplete:c.ended)
            try p.start();try p.appendVerified(Array(try fixture().prefix(40)))
            p.finish(expectedCompressedBytes:nil,transportComplete:false)
            let end=try c.waitEnd();XCTAssertFalse(end.complete);XCTAssertEqual(end.reason,"transport_unconfirmed")
            let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:end.directory.appendingPathComponent("manifest.json"))) as? [String:Any])
            XCTAssertEqual(manifest["reason"] as? String,"transport_unconfirmed")
        }
    }
    func testZeroInputWithExplicitFailedStartIsNotInventedDecodeOrRadioFault()throws {
        try temporary{parent in
            let c=PipelineCapture();let p=try ContinuousRecordingPipeline(parent:parent,onProgress:{_ in},onComplete:c.ended)
            try p.start();p.finish(expectedCompressedBytes:0,transportComplete:false,incompleteReason:.startUnconfirmed)
            let end=try c.waitEnd();XCTAssertFalse(end.complete);XCTAssertEqual(end.reason,"start_unconfirmed")
            XCTAssertEqual(end.progress.pcmBytes,0)
        }
    }
    func testExplicitTransportEndReasonsRemainIncomplete()throws {
        for reason in [PipelineTransportEndReason.connectionLost,.deviceEndedWithoutStop,.startUnconfirmed,.tailUnconfirmed,.interrupted] {
            try temporary{parent in
                let c=PipelineCapture();let p=try ContinuousRecordingPipeline(parent:parent,onProgress:{_ in},onComplete:c.ended)
                try p.start();try p.appendVerified(Array(try fixture().prefix(40)))
                p.finish(expectedCompressedBytes:nil,transportComplete:false,incompleteReason:reason)
                let end=try c.waitEnd();XCTAssertFalse(end.complete);XCTAssertEqual(end.reason,reason.rawValue)
                let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:end.directory.appendingPathComponent("manifest.json"))) as? [String:Any])
                XCTAssertEqual(manifest["reason"] as? String,reason.rawValue);XCTAssertEqual(manifest["complete"] as? Bool,false)
            }
        }
    }
    func testSingleBadFrameKeepsLiveCaptureAndPersistsExactGap() throws {
        let good=Array(try fixture().prefix(400))
        // Public frame65 has four all-one padding bits; clearing bit0 is unambiguously invalid.
        var bad=Array(try fixture("checknetwork_en.g722")[65*40..<66*40])
        XCTAssertEqual(bad[39]&0x0f,0x0f);bad[39] &= 0xfe
        try temporary { parent in
            let capture=PipelineCapture()
            let pipeline=try ContinuousRecordingPipeline(parent:parent,onProgress:{_ in capture.changed()},onComplete:capture.ended)
            try pipeline.start();try pipeline.appendVerified(good)
            try capture.waitPCM(pipeline,6400)
            try pipeline.appendVerified(bad+good)
            try capture.waitPCM(pipeline,12800)
            capture.condition.lock();let early=capture.completion;capture.condition.unlock()
            XCTAssertNil(early,"one bad frame must not end a live capture")
            try pipeline.appendVerified(good)
            pipeline.finish(expectedCompressedBytes:1240,transportComplete:true)
            let result=try capture.waitEnd()
            XCTAssertFalse(result.complete)
            XCTAssertEqual(result.reason,"audio_gaps")
            XCTAssertEqual(result.progress.compressedBytes,1240)
            XCTAssertEqual(result.progress.pcmBytes,19200)
            XCTAssertEqual(result.progress.closedSegments,2)
            let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:result.directory.appendingPathComponent("manifest.json"))) as? [String:Any])
            XCTAssertEqual(manifest["missingPCMFrames"] as? Int,1)
            XCTAssertEqual(manifest["timelineCountsMatch"] as? Bool,true)
            XCTAssertEqual(manifest["complete"] as? Bool,false)
        }
    }
    func testDefaultTenMinuteRotationWithBoundedCreditAndContinuousCodec() throws {
        let frames = try fixture()
        XCTAssertEqual(frames.count, 5960)
        try temporary { parent in
            let capture = PipelineCapture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in capture.changed() }, onComplete: capture.ended)
            try pipeline.start()
            // Each credit is below 64KiB; 212 copies represent 631.76 seconds.
            // Waiting uses condition signals, never a spin loop or real-time audio.
            let batch = Array(repeating: frames, count: 10).flatMap { $0 }
            var total = 0
            for _ in 0..<21 {
                try pipeline.appendVerified(batch); total += batch.count
                try capture.waitPCM(pipeline, Int64(total * 16))
            }
            let tail = frames + frames
            try pipeline.appendVerified(tail); total += tail.count
            pipeline.finish(expectedCompressedBytes: total, transportComplete: true)
            let result = try capture.waitEnd()
            XCTAssertTrue(result.complete, result.reason)
            XCTAssertEqual(result.progress.compressedBytes, Int64(total))
            XCTAssertEqual(result.progress.pcmBytes, Int64(total * 16))
            XCTAssertEqual(result.progress.closedSegments, 2)
            XCTAssertEqual(capture.completions, 1)
            let first = try Data(contentsOf: result.directory.appendingPathComponent("pcm-00000000.wav"))
            let second = try Data(contentsOf: result.directory.appendingPathComponent("pcm-00000001.wav"))
            XCTAssertEqual(first.count, 600 * 32000 + 44)
            XCTAssertEqual(first.count + second.count - 88, total * 16)
            XCTAssertNotNil(result.progress.latestPCMURL)
            // Oracle is independent of both the production helper and legacy FFmpeg.
            let expectedPrefix=try reference()
            XCTAssertEqual(expectedPrefix.count,frames.count*16)
            assertReference(Data(first.dropFirst(44).prefix(expectedPrefix.count)),expectedPrefix)
        }
    }
    func testWrongLengthAndIncompleteTransportNeverComplete() throws {
        for mode in 0..<3 {
            try temporary { parent in
                let capture = PipelineCapture(), frames = try fixture()
                let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
                try pipeline.start(); try pipeline.appendVerified(frames)
                pipeline.finish(expectedCompressedBytes: mode == 2 ? nil : frames.count + (mode == 0 ? 40 : 0), transportComplete: mode != 1)
                let result = try capture.waitEnd()
                XCTAssertFalse(result.complete)
                XCTAssertEqual(result.progress.pcmBytes, Int64(frames.count * 16))
                XCTAssertTrue(FileManager.default.fileExists(atPath: result.directory.appendingPathComponent("manifest.json").path))
            }
        }
    }
    func testCancellationIsImmediateAndCompletionIsOnce() throws {
        try temporary { parent in
            let capture = PipelineCapture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            try pipeline.start(); try pipeline.appendVerified(try fixture())
            pipeline.cancel(); pipeline.cancel(); pipeline.finish(expectedCompressedBytes: 5960, transportComplete: true)
            XCTAssertThrowsError(try pipeline.appendVerified(Array(repeating: 0, count: 40)))
            let result = try capture.waitEnd()
            XCTAssertFalse(result.complete); XCTAssertEqual(result.reason, "cancelled"); XCTAssertEqual(capture.completions, 1)
        }
    }
    func testValidSaturationCompletesAndPersistsExactCounts() throws {
        try temporary { parent in
            let capture = PipelineCapture(), frames = try fixture("checknetwork_en.g722")
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            try pipeline.start(); try pipeline.appendVerified(frames)
            pipeline.finish(expectedCompressedBytes: frames.count, transportComplete: true)
            let result = try capture.waitEnd()
            XCTAssertTrue(result.complete,result.reason)
            XCTAssertEqual(result.progress.missingFrames,0)
            XCTAssertEqual(result.progress.saturationFrames,1)
            XCTAssertEqual(result.progress.compressedBytes,226*40)
            XCTAssertEqual(result.progress.pcmBytes,226*640)
            let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:result.directory.appendingPathComponent("manifest.json"))) as? [String:Any])
            XCTAssertEqual(manifest["complete"] as? Bool,true)
            XCTAssertEqual(manifest["timelineCountsMatch"] as? Bool,true)
            XCTAssertEqual(manifest["missingPCMFrames"] as? Int,0)
            XCTAssertEqual(manifest["validSaturationFrames"] as? Int,1)
            let wav=try Data(contentsOf:result.directory.appendingPathComponent("pcm-00000000.wav"))
            XCTAssertEqual(wav.count,44+226*640)
            assertReference(Data(wav.dropFirst(44)),try reference("checknetwork_en.s16le"))
        }
    }
    func testArchiveAppendOrFinalizationFailureNeverCompletes() throws {
        for failAppend in [false, true] {
            try temporary { parent in
                let capture = PipelineCapture(), frames = try fixture()
                let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
                // Deliberate collision only inside this test's newly-created archive.
                // Existing Archive permission/security behavior is tested separately.
                let name = failAppend ? "compressed-00000000.siren.part" : "manifest.json"
                try Data().write(to: pipeline.directory.appendingPathComponent(name), options: .withoutOverwriting)
                try pipeline.start(); try pipeline.appendVerified(frames)
                pipeline.finish(expectedCompressedBytes: frames.count, transportComplete: true)
                let result = try capture.waitEnd()
                XCTAssertFalse(result.complete)
                XCTAssertEqual(result.reason, "io_error")
                if !failAppend { XCTAssertEqual(result.progress.pcmBytes, Int64(frames.count * 16)) }
            }
        }
    }
    func testQueueBackpressureAndAlignmentCannotComplete() throws {
        try temporary { parent in
            let capture = PipelineCapture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            XCTAssertThrowsError(try pipeline.appendVerified([0]))
            try pipeline.start()
            XCTAssertThrowsError(try pipeline.appendVerified(Array(repeating: 0, count: 65560)))
            pipeline.finish(expectedCompressedBytes: 65560, transportComplete: true)
            XCTAssertFalse(try capture.waitEnd().complete)
        }
    }
    func testQueuedRawBudgetIsAtomicAndAcceptedPrefixSurvivesBackpressure() throws {
        try temporary { parent in
            let capture = PipelineCapture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            pipeline.ioAppendHook = { entered.signal(); _ = release.wait(timeout: .now() + 4) }
            try pipeline.start()
            try pipeline.appendVerified(Array(repeating: 0, count: 40000))
            XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
            try pipeline.appendVerified(Array(repeating: 0, count: 25520))
            XCTAssertThrowsError(try pipeline.appendVerified(Array(repeating: 0, count: 40)))
            // Both accepted raw tasks remain queued; cancellation must not erase them.
            release.signal(); release.signal()
            let result = try capture.waitEnd()
            XCTAssertFalse(result.complete)
            XCTAssertEqual(result.reason, "interrupted")
            XCTAssertEqual(result.progress.compressedBytes, 65520)
        }
    }
    func testAcceptedAppendCannotBeOvertakenByConcurrentFinish() throws {
        try temporary { parent in
            let capture = PipelineCapture(), frames = try fixture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            let admitted = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let appended = DispatchSemaphore(value: 0), finishing = DispatchSemaphore(value: 0)
            pipeline.inputAdmissionHook = { admitted.signal(); _ = release.wait(timeout: .now() + 4) }
            try pipeline.start()
            DispatchQueue.global().async { defer { appended.signal() }; try? pipeline.appendVerified(frames) }
            XCTAssertEqual(admitted.wait(timeout: .now() + 2), .success)
            DispatchQueue.global().async {
                pipeline.finish(expectedCompressedBytes: frames.count, transportComplete: true); finishing.signal()
            }
            // Give finish a chance to race; it must not submit EOF ahead of admission.
            XCTAssertEqual(finishing.wait(timeout: .now() + 0.1), .timedOut)
            release.signal()
            XCTAssertEqual(appended.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(finishing.wait(timeout: .now() + 2), .success)
            let result = try capture.waitEnd()
            XCTAssertTrue(result.complete, result.reason)
            XCTAssertEqual(result.progress.pcmBytes, Int64(frames.count * 16))
        }
    }
    func testFinishOrCancelBeforeStartRetainsIncompleteArchive() throws {
        for cancel in [false, true] {
            try temporary { parent in
                let capture = PipelineCapture()
                let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
                if cancel { pipeline.cancel() }
                else { pipeline.finish(expectedCompressedBytes: nil, transportComplete: false) }
                let result = try capture.waitEnd()
                XCTAssertFalse(result.complete)
                XCTAssertEqual(result.progress.compressedBytes, 0)
                XCTAssertEqual(result.progress.pcmBytes, 0)
                XCTAssertThrowsError(try pipeline.start())
                XCTAssertTrue(FileManager.default.fileExists(atPath: result.directory.appendingPathComponent("manifest.json").path))
            }
        }
    }
    func testFailureSignalsControlBeforeBlockedArchiveCanFinalize() throws {
        try temporary { parent in
            let capture=PipelineCapture(),blocked=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
            let notified=expectation(description:"terminal failure reaches microphone control promptly")
            weak var weakPipeline:ContinuousRecordingPipeline?
            let pipeline=try ContinuousRecordingPipeline(parent:parent,onFailure:{reason in
                _=weakPipeline?.progress // Must not run under the admission lock.
                XCTAssertEqual(reason,"interrupted");notified.fulfill()
            },onProgress:{_ in},onComplete:capture.ended)
            weakPipeline=pipeline
            pipeline.ioAppendHook={blocked.signal();_=release.wait(timeout:.now()+4)}
            try pipeline.start();try pipeline.appendVerified(Array(repeating:0,count:65520))
            XCTAssertEqual(blocked.wait(timeout:.now()+2),.success)
            XCTAssertThrowsError(try pipeline.appendVerified(Array(repeating:0,count:40)))
            wait(for:[notified],timeout:2)
            capture.condition.lock();XCTAssertNil(capture.completion);capture.condition.unlock()
            release.signal()
            XCTAssertFalse(try capture.waitEnd().complete)
            withExtendedLifetime(pipeline){}
        }
    }
    func testDailyCaptureAnchorSplitsAtMidnightWithoutRestartingCodec() throws {
        let frames=try fixture()
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(identifier:"Asia/Shanghai")!
        let start=ISO8601DateFormatter().date(from:"2026-12-01T15:59:59Z")!
        try temporary {parent in
            let capture=PipelineCapture()
            let pipeline=try ContinuousRecordingPipeline(parent:parent,dailyFolders:true,archiveStartDate:start.addingTimeInterval(-2),archiveCalendar:calendar,onProgress:{_ in},onComplete:capture.ended)
            try pipeline.start();try pipeline.setCaptureStartDate(start)
            XCTAssertThrowsError(try pipeline.setCaptureStartDate(start))
            try pipeline.appendVerified(frames)
            XCTAssertThrowsError(try pipeline.setCaptureStartDate(start))
            pipeline.finish(expectedCompressedBytes:frames.count,transportComplete:true)
            let result=try capture.waitEnd();XCTAssertTrue(result.complete,result.reason)
            XCTAssertEqual(capture.completions,1);XCTAssertEqual(result.progress.closedSegments,2)
            let name=result.directory.lastPathComponent
            let first=try Data(contentsOf:parent.appendingPathComponent("2026-12-01/"+name+"/pcm-00000000.wav"))
            let second=try Data(contentsOf:parent.appendingPathComponent("2026-12-02/"+name+"/pcm-00000001.wav"))
            XCTAssertEqual(first.count,32000+44)
            XCTAssertEqual(second.count,frames.count*16-32000+44)
            XCTAssertEqual(result.progress.latestPCMURL?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent,"2026-12-02")
            // Midnight rotation must preserve the independent continuous oracle without reset.
            let expected=try reference()
            XCTAssertEqual(expected.count,frames.count*16)
            assertReference(Data(first.dropFirst(44))+Data(second.dropFirst(44)),expected)
        }
    }
    func testStartAndFinishStateValidation() throws {
        try temporary { parent in
            let capture = PipelineCapture(), frames = try fixture()
            let pipeline = try ContinuousRecordingPipeline(parent: parent, onProgress: { _ in }, onComplete: capture.ended)
            XCTAssertThrowsError(try pipeline.appendVerified(frames))
            try pipeline.start(); XCTAssertThrowsError(try pipeline.start())
            try pipeline.appendVerified(frames)
            pipeline.finish(expectedCompressedBytes: frames.count, transportComplete: true)
            pipeline.finish(expectedCompressedBytes: 0, transportComplete: false)
            XCTAssertThrowsError(try pipeline.appendVerified(frames))
            XCTAssertTrue(try capture.waitEnd().complete)
        }
    }
}
