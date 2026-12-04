import XCTest
import KeeperCore

final class SirenWAVTests:XCTestCase {
    func testCarrierPreservesCompressedPayloadAndCountsSamples() throws {
        let bytes=Array(repeating:UInt8(7),count:80)
        let data=try SirenWAV.carrier(bytes)
        XCTAssertEqual(Array(data.prefix(4)),Array("RIFF".utf8))
        XCTAssertEqual(Array(data.suffix(80)),bytes)
        XCTAssertEqual(data.count,138)
    }
    func testInvalidAndOversizedInputsRejected() {
        for n in [0,1,39,41,400040] {XCTAssertThrowsError(try SirenWAV.carrier(Array(repeating:0,count:n)))}
    }
    func testPCMValidatorRejectsCarrierAndTruncation() throws {
        let carrier=try SirenWAV.carrier(Array(repeating:0,count:40))
        XCTAssertFalse(SirenWAV.validatePCM(carrier,compressedBytes:40))
        var pcm=Array("RIFF".utf8)+[UInt8](repeating:0,count:40)
        XCTAssertFalse(SirenWAV.validatePCM(pcm,compressedBytes:40))
        pcm=[];XCTAssertFalse(SirenWAV.validatePCM(pcm,compressedBytes:0))
    }
    func testValidPCMAndWrongRateChannelsLength() {
        func little(_ n:Int,_ count:Int)->[UInt8]{(0..<count).map{UInt8((n>>(8*$0))&255)}}
        var data=Array("RIFF".utf8)+little(676,4)+Array("WAVEfmt ".utf8)+little(16,4)
        data += little(1,2)+little(1,2)+little(16000,4)+little(32000,4)+little(2,2)+little(16,2)
        data += Array("data".utf8)+little(640,4)+Array(repeating:0,count:640)
        XCTAssertTrue(SirenWAV.validatePCM(data,compressedBytes:40))
        var bad=data;bad[24]=0;XCTAssertFalse(SirenWAV.validatePCM(bad,compressedBytes:40))
        bad=data;bad[22]=2;XCTAssertFalse(SirenWAV.validatePCM(bad,compressedBytes:40))
        XCTAssertFalse(SirenWAV.validatePCM(Array(data.dropLast()),compressedBytes:40))
        XCTAssertFalse(SirenWAV.validatePCM(data,compressedBytes:80))
    }
}
