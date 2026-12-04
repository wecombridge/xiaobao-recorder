import XCTest
import Foundation
@testable import KeeperCore

final class SirenTimelineDecoderTests:XCTestCase {
    private func fixture(_ name:String="power_not_good_en.g722") throws -> [UInt8] {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        return Array(try Data(contentsOf:root.appendingPathComponent("Fixtures/SirenReference/\(name)")))
    }
    private func reference(_ name:String)throws->Data {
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
    private func badPaddingFrame()throws->[UInt8] {
        var bytes=Array(try fixture("checknetwork_en.g722")[65*40..<66*40])
        XCTAssertEqual(bytes[39]&0x0f,0x0f);bytes[39] &= 0xfe
        return bytes
    }
    func testPublicFixtureMatchesIndependentReferencePCM() throws {
        let bytes=try fixture(),done=expectation(description:"timeline")
        var timeline=Data(),next:Int64=0
        let decoder=try SirenTimelineDecoder(onFrame:{data,index in
            XCTAssertEqual(data.count,640);XCTAssertEqual(index,next);next+=1;timeline.append(data);return true
        },onGap:{_,_ in XCTFail("unexpected gap");return true},onComplete:{result in
            guard case let .success(s)=result else{XCTFail("\(result)");done.fulfill();return}
            XCTAssertEqual(s.missingFrames,0);XCTAssertEqual(s.pcmBytes,bytes.count/40*640);done.fulfill()
        })
        try decoder.start();try decoder.append(bytes);decoder.finish()
        wait(for:[done],timeout:12);assertReference(timeline,try reference("power_not_good_en.s16le"))
    }
    func testPublicChecknetworkCompletesEveryFrameIncludingValidSaturation()throws {
        let bytes=try fixture("checknetwork_en.g722"),done=expectation(description:"public valid saturation")
        var gaps=[Int64](),indices=[Int64](),saturated=[Int64](),pcm=Data()
        let decoder=try SirenTimelineDecoder(onFrame:{data,index in indices.append(index);pcm.append(data);return true},onGap:{start,_ in gaps.append(start);return true},onSaturation:{index in saturated.append(index);return true},onComplete:{result in
            guard case let .success(stats)=result else{XCTFail("\(result)");done.fulfill();return}
            XCTAssertEqual(stats.missingFrames,0);XCTAssertEqual(stats.saturationFrames,1);XCTAssertEqual(stats.pcmBytes,226*640);done.fulfill()
        })
        try decoder.start();try decoder.append(bytes);decoder.finish();wait(for:[done],timeout:8)
        XCTAssertTrue(gaps.isEmpty);XCTAssertEqual(indices,Array(0..<226).map(Int64.init));XCTAssertEqual(saturated,[66])
        let expected=try reference("checknetwork_en.s16le");assertReference(pcm,expected)
        if pcm.count>=68*640 {
            XCTAssertEqual(pcm.subdata(in:65*640..<68*640),expected.subdata(in:65*640..<68*640))
        }
    }
    func testSyntheticTonesAndEncoderSaturationMatchIndependentReference()throws {
        for (input,output,saturationCount) in [("tone0.g722","tone0.ref.s16le",0),("tone1.g722","tone1.ref.s16le",0),("synthetic_encoder_saturation.g722","synthetic_encoder_saturation.s16le",1)] {
            let bytes=Array(try reference(input)),done=expectation(description:input)
            var pcm=Data(),indices=[Int64](),saturated=[Int64]()
            let decoder=try SirenTimelineDecoder(onFrame:{data,index in XCTAssertEqual(data.count,640);indices.append(index);pcm.append(data);return true},onGap:{_,_ in XCTFail("synthetic reference cannot have gaps");return true},onSaturation:{index in saturated.append(index);return true},onComplete:{result in
                guard case let .success(stats)=result else{XCTFail("\(result)");done.fulfill();return}
                XCTAssertEqual(stats.missingFrames,0);XCTAssertEqual(stats.saturationFrames,saturationCount);XCTAssertEqual(stats.pcmBytes,bytes.count/40*640);done.fulfill()
            })
            try decoder.start();try decoder.append(bytes);decoder.finish();wait(for:[done],timeout:8)
            XCTAssertEqual(indices,Array(0..<bytes.count/40).map(Int64.init));XCTAssertEqual(saturated.count,saturationCount)
            assertReference(pcm,try reference(output))
        }
    }
    func testBadFramesAtHeadMiddleTailPreserveIndices() throws {
        let clean=Array(try fixture().prefix(400))
        for position in [0,5,10] {
            let bad=try badPaddingFrame()
            var bytes=clean;bytes.insert(contentsOf:bad,at:position*40)
            let done=expectation(description:"gap \(position)");var events:[Int64]=[];var gaps:[Int64]=[]
            let decoder=try SirenTimelineDecoder(onFrame:{data,index in XCTAssertEqual(data.count,640);events.append(index);return true},onGap:{start,count in XCTAssertEqual(count,1);gaps.append(start);return true},onComplete:{result in
                guard case let .success(s)=result else{XCTFail("\(result)");done.fulfill();return}
                XCTAssertEqual(s.missingFrames,1);done.fulfill()
            })
            try decoder.start();try decoder.append(bytes);decoder.finish();wait(for:[done],timeout:12)
            XCTAssertEqual(gaps,[Int64(position)]);XCTAssertEqual(events,(0..<11).map(Int64.init).filter{$0 != Int64(position)})
        }
    }
    private var crcHeader:String {"#software: Lavf62.12.102\n#tb 0: 1/16000\n#media_type 0: audio\n#codec_id 0: pcm_s16le\n#sample_rate 0: 16000\n#channel_layout_name 0: mono\n"}
    private func rows(_ indices:[Int])->String {indices.map{"0, \($0*320), \($0*320), 320, 640, 0x00000000\n"}.joined()}
    private var badDiagnostic:String {"Error submitting packet to decoder: Invalid data found when processing input\n"}
    private func fakeChild(metadata:String,pcmBytes:Int,acceptedFrames:Int=1,status:Int=0,pcmFirst:Bool=false,requireNative:Bool=false,onSaturation:((Int64)->Bool)?=nil,onFrame:((Data,Int64)->Bool)?=nil,onGap:((Int64,Int64)->Bool)?=nil)throws->Result<SirenTimelineDecoder.Statistics,SirenStreamDecoder.Failure> {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("B01ATimelineTests-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer{assert(directory.lastPathComponent.hasPrefix("B01ATimelineTests-"));try? FileManager.default.removeItem(at:directory)}
        let executable=directory.appendingPathComponent("child.sh")
        let meta="/usr/bin/printf '%s' '\(metadata)' >&2\n"
        let pcm="/bin/dd if=/dev/zero bs=\(max(1,pcmBytes)) count=\(pcmBytes>0 ? 1:0) 2>/dev/null\n"
        let script="#!/bin/sh\n/bin/dd of=/dev/null 2>/dev/null\n"+(pcmFirst ? pcm+meta:meta+pcm)+"exit \(status)\n"
        try Data(script.utf8).write(to:executable);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        let done=expectation(description:"script completed");var result:Result<SirenTimelineDecoder.Statistics,SirenStreamDecoder.Failure>?
        let decoder=try SirenTimelineDecoder(executableURL:executable,requireNative:requireNative,onFrame:onFrame ?? {_,_ in true},onGap:onGap ?? {_,_ in true},onSaturation:onSaturation ?? {_ in true},onComplete:{result=$0;done.fulfill()})
        try decoder.start()
        var remaining=acceptedFrames*40
        while remaining>0 {
            let count=min(60_000,remaining)
            try decoder.append(Array(repeating:0,count:count));remaining-=count
            if remaining>0 {
                let drained=XCTNSPredicateExpectation(predicate:NSPredicate{_,_ in decoder.queuedInputBytes==0},object:nil)
                wait(for:[drained],timeout:3)
            }
        }
        decoder.finish()
        withExtendedLifetime(decoder){wait(for:[done],timeout:8)}
        XCTAssertEqual(decoder.queuedOutputBytes,0);XCTAssertEqual(decoder.queuedInputBytes,0)
        return try XCTUnwrap(result)
    }
    private func liveChild(metadata:String,pcmBytes:Int,acceptedFrames:Int,afterOutput:String="",onFrame:@escaping(Data,Int64)->Bool,onGap:@escaping(Int64,Int64)->Bool,onComplete:@escaping(Result<SirenTimelineDecoder.Statistics,SirenStreamDecoder.Failure>)->Void)throws->(SirenTimelineDecoder,URL) {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("B01ATimelineTests-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let executable=directory.appendingPathComponent("live-child.sh")
        let inputBytes=Data("B01ASIRN1\n".utf8).count+acceptedFrames*40
        let script="#!/bin/sh\n/bin/dd bs=1 count=\(inputBytes) of=/dev/null 2>/dev/null\n/usr/bin/printf '%s' '\(metadata)' >&2\n/bin/dd if=/dev/zero bs=\(max(1,pcmBytes)) count=\(pcmBytes>0 ? 1:0) 2>/dev/null\n\(afterOutput)\nexec 3>&2\nexec /bin/dd of=/dev/null 2>/dev/null\n"
        try Data(script.utf8).write(to:executable);try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        let decoder=try SirenTimelineDecoder(executableURL:executable,onFrame:onFrame,onGap:onGap,onComplete:onComplete)
        try decoder.start();try decoder.append(Array(repeating:0,count:acceptedFrames*40));return (decoder,directory)
    }
    private func removeLiveChild(_ directory:URL) {
        assert(directory.lastPathComponent.hasPrefix("B01ATimelineTests-"));try? FileManager.default.removeItem(at:directory)
    }
    func testFourBadPacketsStopWithoutFollowingMetadataOrFinish()throws {
        let done=expectation(description:"four bad packets fail immediately")
        let (decoder,directory)=try liveChild(metadata:crcHeader+String(repeating:badDiagnostic,count:4),pcmBytes:0,acceptedFrames:4,onFrame:{_,_ in XCTFail("unexpected PCM");return true},onGap:{_,_ in XCTFail("unconfirmed gap");return true},onComplete:{result in
            guard case .failure(.sampleCount)=result else{XCTFail("\(result)");done.fulfill();return};done.fulfill()
        })
        defer{decoder.cancel();removeLiveChild(directory)}
        wait(for:[done],timeout:3)
    }
    func testOldDescriptorCannotHideFourUnresolvedBadPacketsWithoutFinish()throws {
        let done=expectation(description:"unresolved four-bad run has finite deadline")
        let meta=crcHeader+rows([0])+badDiagnostic+badDiagnostic+rows([1])+badDiagnostic+badDiagnostic
        var frames=[Int64]()
        let (decoder,directory)=try liveChild(metadata:meta,pcmBytes:1280,acceptedFrames:6,onFrame:{_,index in frames.append(index);return true},onGap:{_,_ in XCTFail("no exact gap location yet");return true},onComplete:{result in
            guard case .failure(.sampleCount)=result else{XCTFail("\(result)");done.fulfill();return};done.fulfill()
        })
        defer{decoder.cancel();removeLiveChild(directory)}
        wait(for:[done],timeout:3);XCTAssertEqual(frames,[0,1])
    }
    func testPairedIsolatedGapsCancelUnresolvedBadRunDeadline()throws {
        let frame=expectation(description:"isolated gaps paired"),live=expectation(description:"old deadline elapsed"),done=expectation(description:"finished successfully")
        let meta=crcHeader+(0..<9).map{$0%2==0 ? rows([$0]):badDiagnostic}.joined()
        let (decoder,directory)=try liveChild(metadata:meta,pcmBytes:5*640,acceptedFrames:9,onFrame:{_,index in if index==8 {frame.fulfill()};return true},onGap:{_,count in XCTAssertEqual(count,1);return true},onComplete:{result in
            guard case let .success(stats)=result else{XCTFail("\(result)");done.fulfill();return};XCTAssertEqual(stats.missingFrames,4);done.fulfill()
        })
        defer{decoder.cancel();removeLiveChild(directory)}
        wait(for:[frame],timeout:2)
        DispatchQueue.main.asyncAfter(deadline:.now()+1.2){live.fulfill()}
        wait(for:[live],timeout:2);decoder.finish();wait(for:[done],timeout:3)
    }
    func testUnconfirmedGapCannotEscapeAndHasFiniteDeadlineWithoutFinish()throws {
        let done=expectation(description:"missing diagnostic times out")
        let (decoder,directory)=try liveChild(metadata:crcHeader+rows([1]),pcmBytes:640,acceptedFrames:2,onFrame:{_,_ in XCTFail("frame escaped before gap evidence");return true},onGap:{_,_ in XCTFail("gap escaped before evidence");return true},onComplete:{result in
            guard case .failure(.diagnostic)=result else{XCTFail("\(result)");done.fulfill();return};done.fulfill()
        })
        defer{decoder.cancel();removeLiveChild(directory)}
        wait(for:[done],timeout:3)
    }
    func testDelayedBadDiagnosticConfirmsPendingGapBeforeCallbacks()throws {
        let frame=expectation(description:"confirmed frame"),done=expectation(description:"completed")
        var events=[String]()
        let (decoder,directory)=try liveChild(metadata:crcHeader+"[aist#0:0/siren @ 0x1234] [dec:siren @ 0xabcd] "+rows([1]),pcmBytes:640,acceptedFrames:2,afterOutput:"/bin/sleep 0.15\n/usr/bin/printf '%s' '\(badDiagnostic)' >&2",onFrame:{_,index in events.append("f\(index)");frame.fulfill();return true},onGap:{start,count in events.append("g\(start)/\(count)");return true},onComplete:{result in
            guard case let .success(stats)=result else{XCTFail("\(result)");done.fulfill();return};XCTAssertEqual(stats.missingFrames,1);done.fulfill()
        })
        defer{decoder.cancel();removeLiveChild(directory)}
        wait(for:[frame],timeout:2);decoder.finish();wait(for:[done],timeout:3);XCTAssertEqual(events,["g0/1","f1"])
    }
    func testUnconfirmedGapAtEOFFailsWithoutCallbacks()throws {
        let result=try fakeChild(metadata:crcHeader+rows([1]),pcmBytes:640,acceptedFrames:2,onFrame:{_,_ in XCTFail("unconfirmed frame");return true},onGap:{_,_ in XCTFail("unconfirmed gap");return true})
        guard case .failure(.diagnostic)=result else{return XCTFail("\(result)")}
    }
    func testMetadataAndPCMMatchInEitherArrivalOrder()throws {
        for first in [false,true] {
            let result=try fakeChild(metadata:crcHeader+rows([0]),pcmBytes:640,pcmFirst:first)
            XCTAssertEqual(try result.get().pcmBytes,640)
        }
    }
    func testMalformedChildFailsRatherThanDroppingReorderingOrFillingPCM()throws {
        let cases:[(String,Int,Int,SirenStreamDecoder.Failure)]=[
            (crcHeader+"unknown diagnostic\n",0,0,.diagnostic),
            (crcHeader+rows([1]),640,0,.sampleCount),
            (crcHeader+rows([0,0]),1280,0,.sampleCount),
            (crcHeader+rows([0]),639,0,.sampleCount),
            (crcHeader+rows([0]),641,0,.sampleCount),
            (crcHeader+rows([0]),0,0,.sampleCount),
            (crcHeader,640,0,.sampleCount),
            (crcHeader+badDiagnostic+rows([0]),640,0,.sampleCount),
            (crcHeader+rows([0]).replacingOccurrences(of:"0x00000000",with:"0x00000001"),640,0,.sampleCount),
            (crcHeader+rows([0]),640,7,.process)
        ]
        for (meta,count,status,expected) in cases {
            let result=try fakeChild(metadata:meta,pcmBytes:count,status:status)
            guard case let .failure(failure)=result else{XCTFail("unexpected \(result)");continue}
            XCTAssertEqual(failure,expected)
        }
    }
    func testRecoveryBudgetsAndGapOrdering()throws {
        var events=[String]()
        let okay=try fakeChild(metadata:crcHeader+rows([0])+String(repeating:badDiagnostic,count:3)+rows([4]),pcmBytes:1280,acceptedFrames:5,onFrame:{_,index in events.append("f\(index)");return true},onGap:{start,count in events.append("g\(start)/\(count)");return true})
        XCTAssertEqual(try okay.get().missingFrames,3);XCTAssertEqual(events,["f0","g1/3","f4"])
        for (frames,indices,bad) in [(6,[0,5],4),(23,Array(stride(from:0,through:22,by:2)),11)] {
            XCTAssertEqual(frames-indices.count,bad)
            let meta=crcHeader+(0..<frames).map{indices.contains($0) ? rows([$0]):badDiagnostic}.joined()
            let result=try fakeChild(metadata:meta,pcmBytes:indices.count*640,acceptedFrames:frames)
            guard case .failure(.sampleCount)=result else{XCTFail("budget accepted: \(result)");continue}
        }
        let gaps=Set(Array(stride(from:1,through:19,by:2))+[1501])
        let indices=(0..<1503).filter{!gaps.contains($0)}
        let resetMetadata=crcHeader+(0..<1503).map{gaps.contains($0) ? badDiagnostic:rows([$0])}.joined()
        let reset=try fakeChild(metadata:resetMetadata,pcmBytes:indices.count*640,acceptedFrames:1503)
        XCTAssertEqual(try reset.get().missingFrames,11)
    }
    func testBoundedOutputAndDownstreamRefusal()throws {
        let overflow=try fakeChild(metadata:crcHeader,pcmBytes:2_097_152)
        guard case .failure(.backpressure)=overflow else{return XCTFail("output was unbounded: \(overflow)")}
        let refused=try fakeChild(metadata:crcHeader+rows([0]),pcmBytes:640,onFrame:{_,_ in false})
        guard case .failure(.backpressure)=refused else{return XCTFail("refused frame accepted")}
        let refusedGap=try fakeChild(metadata:crcHeader+badDiagnostic+rows([1]),pcmBytes:640,acceptedFrames:2,onGap:{_,_ in false})
        guard case .failure(.backpressure)=refusedGap else{return XCTFail("refused gap accepted")}
    }
    func testMetadataFIFOIsBoundedAndEmptyInputCannotSucceed()throws {
        let overflow=try fakeChild(metadata:crcHeader+rows(Array(0..<2050)),pcmBytes:0,acceptedFrames:2050)
        guard case .failure(.backpressure)=overflow else{return XCTFail("metadata was unbounded: \(overflow)")}
        let empty=try fakeChild(metadata:crcHeader,pcmBytes:0,acceptedFrames:0)
        guard case .failure(.sampleCount)=empty else{return XCTFail("empty decode succeeded")}
    }
    func testNativeSaturationRequiresPairedPCMAndChecksumAndHonorsRefusal()throws {
        let native=crcHeader.replacingOccurrences(of:"#software: Lavf62.12.102",with:"#software: B01ASirenDecoder 1")
        let metadata=native+"SIREN_VALID_SATURATION frame=0\n"+rows([0])
        for first in [false,true] {
            var events=[String]()
            let result=try fakeChild(metadata:metadata,pcmBytes:640,pcmFirst:first,requireNative:true,onSaturation:{index in events.append("s\(index)");return true},onFrame:{_,index in events.append("f\(index)");return true})
            XCTAssertEqual(try result.get().saturationFrames,1);XCTAssertEqual(events,["f0","s0"])
        }
        for (count,checksum) in [(0,"0x00000000"),(639,"0x00000000"),(640,"0x00000001")] {
            let result=try fakeChild(metadata:metadata.replacingOccurrences(of:"0x00000000",with:checksum),pcmBytes:count,requireNative:true,onSaturation:{_ in XCTFail("unpaired saturation escaped");return true},onFrame:{_,_ in XCTFail("invalid PCM escaped");return true})
            guard case .failure(.sampleCount)=result else{XCTFail("\(result)");continue}
        }
        let refused=try fakeChild(metadata:metadata,pcmBytes:640,requireNative:true,onSaturation:{_ in false})
        guard case .failure(.backpressure)=refused else{return XCTFail("saturation refusal accepted: \(refused)")}
        let frameRefused=try fakeChild(metadata:metadata,pcmBytes:640,requireNative:true,onSaturation:{_ in XCTFail("saturation after refused PCM");return true},onFrame:{_,_ in false})
        guard case .failure(.backpressure)=frameRefused else{return XCTFail("frame refusal accepted: \(frameRefused)")}
    }
    func testInvalidLifecycleAndCancelBeforeStart()throws {
        let done=expectation(description:"prestart cancelled")
        let decoder=try SirenTimelineDecoder(onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{result in
            guard case .failure(.cancelled)=result else{XCTFail("\(result)");done.fulfill();return};done.fulfill()
        })
        XCTAssertThrowsError(try decoder.append(Array(repeating:0,count:40)))
        decoder.cancel();XCTAssertThrowsError(try decoder.start());wait(for:[done],timeout:3)
        XCTAssertThrowsError(try SirenTimelineDecoder(maxQueuedInputBytes:39,onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{_ in}))
        XCTAssertThrowsError(try SirenTimelineDecoder(maxQueuedInputBytes:65537,onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{_ in}))
        let finished=expectation(description:"normally finished")
        let normal=try SirenTimelineDecoder(onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{_ in finished.fulfill()})
        try normal.start();XCTAssertThrowsError(try normal.start());try normal.append(Array(try fixture().prefix(400)))
        normal.finish();normal.finish();XCTAssertThrowsError(try normal.append(Array(repeating:0,count:40)));wait(for:[finished],timeout:5)
    }
    func testAcceptedAppendCannotBeOvertakenByFinish()throws {
        let bytes=try fixture(),admitted=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0),returned=DispatchSemaphore(value:0),done=expectation(description:"EOF ordered")
        let decoder=try SirenTimelineDecoder(onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{result in
            guard case let .success(stats)=result else{XCTFail("\(result)");done.fulfill();return};XCTAssertEqual(stats.compressedBytes,bytes.count);done.fulfill()
        })
        decoder.inputAdmissionHook={admitted.signal();_=release.wait(timeout:.now()+3)}
        try decoder.start();DispatchQueue.global().async{defer{returned.signal()};try? decoder.append(bytes)}
        XCTAssertEqual(admitted.wait(timeout:.now()+2),.success)
        DispatchQueue.global().async{decoder.finish()};release.signal()
        XCTAssertEqual(returned.wait(timeout:.now()+2),.success);withExtendedLifetime(decoder){wait(for:[done],timeout:8)}
    }
    func testAdmissionCancelAndDownstreamBackpressure() throws {
        let done=expectation(description:"cancel")
        let decoder=try SirenTimelineDecoder(maxQueuedInputBytes:40,onFrame:{_,_ in true},onGap:{_,_ in true},onComplete:{result in
            guard case .failure(.cancelled)=result else{XCTFail("\(result)");done.fulfill();return};done.fulfill()
        })
        try decoder.start();XCTAssertThrowsError(try decoder.append([0]));XCTAssertThrowsError(try decoder.append(Array(repeating:0,count:80)))
        decoder.cancel();decoder.cancel();wait(for:[done],timeout:5)
    }
}
