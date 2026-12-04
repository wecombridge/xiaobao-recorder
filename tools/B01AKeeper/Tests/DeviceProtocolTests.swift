import XCTest
@testable import KeeperCore

final class DeviceProtocolTests: XCTestCase {
    func testReadPacketsAndDistinctReplyOpcodes() throws {
        let cases: [(PanelCommand, [UInt8], UInt8)] = [
            (.readSN,[0x0f],0x0f), (.readFirmware,[0x11],0x11), (.readResource,[0x12],0x12),
            (.readVolume,[3],1), (.readSleep,[4],2), (.readName,[0x21],0x21),
            (.readLamp,[0x16],0x16), (.readCharging,[0x25],0x25), (.deviceInfoPage(255),[0x27,255],0x27),
            (.stopIncomingData,[0x26],0x26)]
        for (command, packet, opcode) in cases {
            XCTAssertEqual(try command.packet(), packet)
            XCTAssertEqual(command.expectedOpcode, opcode)
            XCTAssertFalse(command.label.isEmpty)
        }
    }
    func testMutationsAndBounds() throws {
        XCTAssertEqual(try PanelCommand.setVolume(0).packet(), [3,0])
        XCTAssertEqual(try PanelCommand.setVolume(4).packet(), [3,4])
        XCTAssertEqual(try PanelCommand.setLamp(true).packet(), [0x16,0])
        XCTAssertEqual(try PanelCommand.setLamp(false).packet(), [0x16,1])
        for n in [180,300,600,900] {
            XCTAssertEqual(try PanelCommand.setSleep(n).packet(), [4, UInt8(n & 255), UInt8(n >> 8),0,0])
        }
        for command: PanelCommand in [.setVolume(-1),.setVolume(5),.setSleep(0),.deviceInfoPage(-1),.deviceInfoPage(256),.setPacketSize(21)] {
            XCTAssertThrowsError(try command.packet())
        }
        for action in PanelRecordAction.allCases {
            XCTAssertEqual(try PanelCommand.record(action).packet(), [0x14,action.rawValue])
            XCTAssertTrue(PanelCommand.record(action).isMutation)
        }
        XCTAssertFalse(PanelCommand.readSN.isMutation)
        XCTAssertTrue(PanelCommand.setName("小豹").isMutation)
    }
    func testNamesUseUTF8BudgetAndVersionOneSuffix() throws {
        let name = String(repeating: "豹", count: 8) + "ab"
        let packet = try PanelCommand.setName(name).packet()
        XCTAssertEqual(packet.count, 28)
        XCTAssertEqual(packet, [0x15] + Array(name.utf8) + [4])
        XCTAssertEqual(try PanelCommand.setName("豹").packet(), [0x15] + Array("豹".utf8) + [4] + Array(repeating: 0, count: 23))
        for name in [String(repeating:"a",count:27),"a\n", "a\u{04}","a\u{7f}","a\u{85}"] {
            XCTAssertThrowsError(try PanelCommand.setName(name).packet())
        }
        XCTAssertEqual(DeviceProtocol.parse([0x21] + Array("豹".utf8) + [4,0,0], for: .readName), .name("豹"))
        XCTAssertNil(DeviceProtocol.parse([0x21,65,4,4], for: .readName))
    }
    func testStrictScalarRepliesAndNoAudioConfusion() {
        XCTAssertEqual(DeviceProtocol.parse([1,4],for:.readVolume),.volume(4))
        XCTAssertNil(DeviceProtocol.parse([3,4],for:.readVolume))
        XCTAssertNil(DeviceProtocol.parse([1,5],for:.readVolume))
        XCTAssertNil(DeviceProtocol.parse([1,4,0],for:.readVolume))
        XCTAssertEqual(DeviceProtocol.parse([0x16,0],for:.readLamp),.lamp(true))
        XCTAssertEqual(DeviceProtocol.parse([0x25,2],for:.readCharging),.charging(2))
        XCTAssertNil(DeviceProtocol.parse([0x25,3],for:.readCharging))
        XCTAssertNil(DeviceProtocol.parse([4,0xb4],for:.readSleep))
        XCTAssertEqual(DeviceProtocol.parse([2,0xb4],for:.readSleep),.sleepSeconds(180))
        // Correct SDK's 2c => 900 bug using the unique official preset low byte.
        XCTAssertEqual(DeviceProtocol.parse([2,0x2c],for:.readSleep),.sleepSeconds(300))
        XCTAssertEqual(DeviceProtocol.parse([2,0xb4,0,0,0],for:.readSleep),.sleepSeconds(180))
    }
    func testFullLengthSleepRepliesOnlyAcceptKnownLE32Presets() {
        for n in [180,300,600,900] {
            let packet:[UInt8]=[2,UInt8(n&255),UInt8(n>>8),0,0]
            XCTAssertEqual(DeviceProtocol.parse(packet,for:.readSleep),.sleepSeconds(n))
            XCTAssertEqual(DeviceProtocol.parse(packet,for:.setSleep(n)),.sleepSeconds(n))
        }
        for packet:[UInt8] in [[2,0xb4,0],[2,0xb4,0,0],[2,0xb4,1,0,0],[2,0,0,0,0],[4,0xb4,0,0,0]] {
            XCTAssertNil(DeviceProtocol.parse(packet,for:.readSleep))
        }
    }
    func testTextDiagnosticsAndMalformedReplies() throws {
        XCTAssertEqual(DeviceProtocol.parse([15,65,66],for:.readSN),.sn("AB"))
        XCTAssertEqual(DeviceProtocol.parse([17,49],for:.readFirmware),.firmware("1"))
        XCTAssertEqual(DeviceProtocol.parse([18,50],for:.readResource),.resource("2"))
        for bytes: [UInt8] in [[],[15],[15,0xff],[15,65,0,66],[99,65]] {
            XCTAssertNil(DeviceProtocol.parse(bytes,for:.readSN))
        }
        let md5 = String(repeating:"a",count:32)
        XCTAssertEqual(try PanelCommand.languageMD5.packet(), [0x30] + Array("n=lang i=v".utf8) + Array(repeating:0,count:29))
        XCTAssertEqual(DeviceProtocol.parse([0x30] + Array(md5.utf8),for:.languageMD5),.languageMD5(md5))
        XCTAssertNil(DeviceProtocol.parse([0x30,65],for:.languageMD5))
        XCTAssertEqual(DeviceProtocol.parse([0x27,0,3,65],for:.deviceInfoPage(0)),.deviceInfoChunk(complete:false,advance:3,bytes:[65]))
        XCTAssertEqual(DeviceProtocol.parse([0x27,1,0],for:.deviceInfoPage(0)),.deviceInfoChunk(complete:true,advance:0,bytes:[]))
        XCTAssertNil(DeviceProtocol.parse([0x27,0,0],for:.deviceInfoPage(0)))
        XCTAssertNil(DeviceProtocol.parse([0x27,0,128],for:.deviceInfoPage(0)))
        XCTAssertEqual(DeviceProtocol.parse([0x14,1],for:.record(.start)),.recordingState(1))
        XCTAssertNil(DeviceProtocol.parse([0x14,2],for:.record(.start)))
        XCTAssertEqual(DeviceProtocol.parse([0x26],for:.stopIncomingData),.stoppedData)
        XCTAssertNil(DeviceProtocol.parse([0x26,0],for:.stopIncomingData))
        XCTAssertEqual(DeviceProtocol.parse([0x15,1],for:.setName("豹")),.acknowledged(true))
        XCTAssertEqual(DeviceProtocol.parse([0x15,0],for:.setName("豹")),.acknowledged(false))
        XCTAssertNil(DeviceProtocol.parse([0x15,2],for:.setName("豹")))
        for (size, code): (Int, UInt8) in [(20,0),(40,1),(80,2)] {
            XCTAssertEqual(try PanelCommand.setPacketSize(size).packet(), [0x20,code])
            XCTAssertEqual(PanelCommand.setPacketSize(size).expectedOpcode, 0x20)
            XCTAssertEqual(DeviceProtocol.parse([0x20,code],for:.setPacketSize(size)),.packetSize(size))
        }
        XCTAssertNil(DeviceProtocol.parse([0x20,3],for:.setPacketSize(40)))
    }
}
