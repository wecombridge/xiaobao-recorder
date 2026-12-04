import Foundation

public enum PanelRecordAction: UInt8, CaseIterable, Sendable, Equatable {
    case start = 1, stop = 2, enter = 3, exit = 4, refuse = 0, pushConfirm = 5
}

public enum PanelProtocolError: Error, Sendable, Equatable {
    case invalidValue(String)
    case unsupported(String)
}

/// Pure command encoding. No transport, logging, or device side effects.
public enum PanelCommand: Sendable, Equatable {
    case readSN, readFirmware, readResource, readVolume, readSleep, readName, readLamp, readCharging
    case setVolume(Int), setSleep(Int), setLamp(Bool), setName(String), setPacketSize(Int)
    case deviceInfoPage(Int), languageMD5, record(PanelRecordAction), stopIncomingData

    /// Reply opcode, which is NOT always the request opcode (03→01, 04→02).
    public var expectedOpcode: UInt8 {
        switch self {
        case .readSN: return 0x0f
        case .readFirmware: return 0x11
        case .readResource: return 0x12
        case .readVolume, .setVolume: return 1
        case .readSleep, .setSleep: return 2
        case .readName: return 0x21
        case .readLamp, .setLamp: return 0x16
        case .readCharging: return 0x25
        case .setName: return 0x15
        case .setPacketSize: return 0x20
        case .deviceInfoPage: return 0x27
        case .languageMD5: return 0x30
        case .record: return 0x14
        case .stopIncomingData: return 0x26
        }
    }

    public var label: String {
        switch self {
        case .readSN: return "读取序列号"
        case .readFirmware: return "读取固件版本"
        case .readResource: return "读取资源版本"
        case .readVolume: return "读取音量"
        case .readSleep: return "读取休眠时间（部分回复受限）"
        case .readName: return "读取设备名称"
        case .readLamp: return "读取呼吸灯"
        case .readCharging: return "读取充电状态"
        case .setVolume: return "设置音量"
        case .setSleep: return "设置休眠秒数"
        case .setLamp: return "设置呼吸灯"
        case .setName: return "设置设备名称"
        case .setPacketSize: return "受控诊断：设置传输包大小"
        case .deviceInfoPage: return "受控诊断：设备信息分页（非闪存备份）"
        case .languageMD5: return "受控诊断：语言配置校验值（非固件）"
        case .record: return "受控诊断：录音控制（非完整录音接收）"
        case .stopIncomingData: return "受控诊断：停止传入数据"
        }
    }

    public var isMutation: Bool {
        switch self {
        case .setVolume, .setSleep, .setLamp, .setName, .setPacketSize, .record, .stopIncomingData: return true
        default: return false
        }
    }

    public func packet() throws -> [UInt8] {
        switch self {
        case .readSN: return [0x0f]
        case .readFirmware: return [0x11]
        case .readResource: return [0x12]
        case .readVolume: return [3]
        case .readSleep: return [4]
        case .readName: return [0x21]
        case .readLamp: return [0x16]
        case .readCharging: return [0x25]
        case .setVolume(let n):
            guard (0...4).contains(n) else { throw PanelProtocolError.invalidValue("音量仅支持0至4") }
            return [3, UInt8(n)]
        case .setSleep(let seconds):
            guard [180,300,600,900].contains(seconds) else { throw PanelProtocolError.unsupported("休眠仅确认180、300、600、900秒") }
            return [4, UInt8(seconds & 255), UInt8(seconds >> 8), 0, 0]
        case .setLamp(let open): return [0x16, open ? 0 : 1]
        case .setName(let name):
            let utf8 = Array(name.utf8)
            guard !utf8.isEmpty, utf8.count <= 26, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw PanelProtocolError.invalidValue("名称最多26个UTF8字节且不得包含控制字符")
            }
            return [0x15] + utf8 + [4] + Array(repeating: 0, count: 26 - utf8.count)
        case .setPacketSize(let size):
            guard let code = [20,40,80].firstIndex(of: size) else {
                throw PanelProtocolError.unsupported("传输包大小仅支持20、40、80字节")
            }
            return [0x20, UInt8(code)]
        case .deviceInfoPage(let page):
            guard (0...255).contains(page) else { throw PanelProtocolError.invalidValue("页参数仅支持0至255") }
            return [0x27, UInt8(page)]
        case .languageMD5:
            let payload = Array("n=lang i=v".utf8)
            return [0x30] + payload + Array(repeating: 0, count: 39 - payload.count)
        case .record(let action): return [0x14, action.rawValue]
        case .stopIncomingData: return [0x26]
        }
    }
}

public enum PanelReply: Sendable, Equatable {
    case sn(String), firmware(String), resource(String), volume(Int), sleepSeconds(Int), name(String)
    case lamp(Bool), charging(Int), packetSize(Int), battery(Int)
    case deviceInfoChunk(complete: Bool, advance: Int, bytes: [UInt8])
    case languageMD5(String), recordingState(Int), stoppedData, acknowledged(Bool)
}

public enum DeviceProtocol {
    /// Deliberately stricter than the Android SDK's unchecked indexing and fallback values.
    public static func parse(_ bytes: [UInt8], for command: PanelCommand) -> PanelReply? {
        guard bytes.first == command.expectedOpcode else { return nil }
        switch command {
        case .readSN: return text(bytes).map(PanelReply.sn)
        case .readFirmware: return text(bytes).map(PanelReply.firmware)
        case .readResource: return text(bytes).map(PanelReply.resource)
        case .readName: return text(bytes, name: true).map(PanelReply.name)
        case .readVolume, .setVolume:
            guard bytes.count == 2, bytes[1] <= 4 else { return nil }
            return .volume(Int(bytes[1]))
        case .readSleep, .setSleep:
            if bytes.count==5 {
                let n=(0..<4).reduce(0){$0 | (Int(bytes[$1+1])<<(8*$1))}
                return [180,300,600,900].contains(n) ? .sleepSeconds(n) : nil
            }
            guard bytes.count == 2 else { return nil }
            // SDK reads one low byte. Correct its 2c→900 bug using the four unique
            // official preset low bytes; this correction still needs device readback validation.
            switch bytes[1] {
            case 0x2c: return .sleepSeconds(300)
            case 0xb4: return .sleepSeconds(180)
            case 0x58: return .sleepSeconds(600)
            case 0x84: return .sleepSeconds(900)
            default: return nil
            }
        case .readLamp, .setLamp:
            guard bytes.count == 2, bytes[1] <= 1 else { return nil }
            return .lamp(bytes[1] == 0)
        case .readCharging:
            guard bytes.count == 2, bytes[1] <= 2 else { return nil }
            return .charging(Int(bytes[1]))
        case .deviceInfoPage(let page):
            guard (0...255).contains(page), bytes.count >= 3, bytes.count <= 512,
                  bytes[1] <= 1, bytes[2] < 128 else { return nil }
            guard bytes[1] == 1 || (bytes[2] > 0 && bytes.count > 3 && page + Int(bytes[2]) <= 255) else { return nil }
            return .deviceInfoChunk(complete: bytes[1] == 1, advance: Int(bytes[2]), bytes: Array(bytes.dropFirst(3)))
        case .languageMD5:
            guard let value = text(bytes), value.utf8.count == 32,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
            return .languageMD5(value)
        case .record(let action):
            guard bytes.count == 2, bytes[1] == action.rawValue else { return nil }
            return .recordingState(Int(bytes[1]))
        case .stopIncomingData:
            guard bytes.count == 1 else { return nil }
            return .stoppedData
        case .setName:
            guard bytes.count == 2, bytes[1] <= 1 else { return nil }
            return .acknowledged(bytes[1] == 1)
        case .setPacketSize(let size):
            guard [20,40,80].contains(size), bytes.count == 2, bytes[1] <= 2 else { return nil }
            return .packetSize([20,40,80][Int(bytes[1])])
        }
    }

    private static func text(_ bytes: [UInt8], name: Bool = false) -> String? {
        guard bytes.count > 1, bytes.count <= (name ? 28 : 512) else { return nil }
        var payload = Array(bytes.dropFirst())
        while payload.last == 0 { payload.removeLast() }
        if name, payload.last == 4 { payload.removeLast() }
        guard !payload.isEmpty, let value = String(bytes: payload, encoding: .utf8),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }
}
