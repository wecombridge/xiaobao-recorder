import Foundation
import XCTest
@testable import KeeperCore

final class SirenTimelineMetadataTests:XCTestCase {
    private let header="#software: Lavf62.12.102\n#tb 0: 1/16000\n#media_type 0: audio\n#codec_id 0: pcm_s16le\n#sample_rate 0: 16000\n#channel_layout_name 0: mono\n"
    private let row="0, 320, 320, 320, 640, 0x00000000\n"
    private var nativeHeader:String {header.replacingOccurrences(of:"#software: Lavf62.12.102",with:"#software: B01ASirenDecoder 1")}
    func testNativeSaturationIsValidatedFrameNotGap() throws {
        var parser=SirenTimelineMetadata(),events=[SirenTimelineMetadata.Event]()
        let input=nativeHeader+"SIREN_VALID_SATURATION frame=0\n0, 0, 0, 320, 640, 0x00000000\nSIREN_INVALID_FRAME frame=1 reason=padding\n0, 640, 640, 320, 640, 0x00000000\n"
        try parser.consume(Data(input.utf8)){events.append($0)};try parser.finish()
        XCTAssertEqual(events,[.saturation(0),.frame(0,0),.badPacket,.frame(2,0)])
    }
    func testNativeProtocolRejectsUnconfirmedSaturationAndMissingSourceIndices() throws {
        for body in ["SIREN_VALID_SATURATION frame=1\n","SIREN_VALID_SATURATION frame=0\nSIREN_VALID_SATURATION frame=0\n","SIREN_INVALID_FRAME frame=0 reason=ignored\n","0, 320, 320, 320, 640, 0x00000000\n","Error submitting packet to decoder: Invalid data found when processing input\n"] {
            var parser=SirenTimelineMetadata();try parser.consume(Data(nativeHeader.utf8)){_ in}
            XCTAssertThrowsError(try parser.consume(Data(body.utf8)){_ in})
        }
        var parser=SirenTimelineMetadata();try parser.consume(Data((nativeHeader+"SIREN_VALID_SATURATION frame=0\n").utf8)){_ in}
        XCTAssertThrowsError(try parser.finish())
    }
    func testArbitraryChunkingAndInterleavedKnownContexts() throws {
        let log="[aist#0:0/siren @ 0x1234] [dec:siren @ 0xabcd] "
        let text=header+log+row+"Error submitting packet to decoder: Invalid data found when processing input\n"
        var parser=SirenTimelineMetadata(),events=[SirenTimelineMetadata.Event]()
        for byte in text.utf8 {try parser.consume(Data([byte])){events.append($0)}}
        try parser.finish();XCTAssertEqual(events,[.frame(1,0),.badPacket])
    }
    func testInvalidHeadersAndDiagnosticsFailClosed() {
        for bad in ["#tb 0: 1/8000\n","#sample_rate 0: 8000\n","#channel_layout_name 0: stereo\n","#codec_id 0: pcm_f32le\n","#unknown: ignored?\n","random error\n","[siren @ 0x123] unsupported error\n","\n"] {
            var parser=SirenTimelineMetadata()
            XCTAssertThrowsError(try parser.consume(Data(bad.utf8)){_ in},bad)
        }
    }
    func testMalformedDescriptorsAndDuplicatePTSFail() throws {
        let badRows=["1, 320, 320, 320, 640, 0x00000000\n","0, 0, 320, 320, 640, 0x00000000\n","0, -320, -320, 320, 640, 0x00000000\n","0, 1, 1, 320, 640, 0x00000000\n","0, 320, 320, 640, 640, 0x00000000\n","0, 320, 320, 320, 639, 0x00000000\n","0, 320, 320, 320, 640, 0xGG000000\n",row+row]
        for bad in badRows {
            var parser=SirenTimelineMetadata();try parser.consume(Data(header.utf8)){_ in}
            XCTAssertThrowsError(try parser.consume(Data(bad.utf8)){_ in},bad)
        }
    }
    func testIncompleteLineAndOversizeLineAndMissingHeadersFail() throws {
        var parser=SirenTimelineMetadata();try parser.consume(Data(header.utf8)){_ in}
        try parser.consume(Data(row.dropLast().utf8)){_ in};XCTAssertThrowsError(try parser.finish())
        parser=SirenTimelineMetadata();XCTAssertThrowsError(try parser.consume(Data(repeating:65,count:2049)){_ in})
        parser=SirenTimelineMetadata();XCTAssertThrowsError(try parser.consume(Data(row.utf8)){_ in})
        parser=SirenTimelineMetadata();XCTAssertThrowsError(try parser.finish())
    }
    func testMetadataDoesNotRetainFrameHistory() throws {
        var parser=SirenTimelineMetadata();try parser.consume(Data(header.utf8)){_ in}
        for index in 0..<10_000 {
            try parser.consume(Data("0, \(index*320), \(index*320), 320, 640, 0x00000000\n".utf8)){event in XCTAssertEqual(event,.frame(Int64(index),0))}
        }
        try parser.finish()
        // Only headers, counters, and the current incomplete line survive; parser size is fixed.
        XCTAssertLessThan(MemoryLayout<SirenTimelineMetadata>.size,256)
    }
}
