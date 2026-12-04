import Foundation

public struct KeeperRestartGate {
    private var pending = false
    public init() {}
    public mutating func request() { pending = true }
    public mutating func cancel() { pending = false }
    public mutating func consume() -> Bool {
        let result = pending
        pending = false
        return result
    }
}

public enum KeeperPhase: String {
    case stopped, waitingBluetooth, scanning, connecting, discoveringServices
    case discoveringCommands, subscribing, writingInit, waitingBind, writingBind
    case awaitingBinding, ready, awaitingHeartbeat, panelBusy, disconnecting, retryWaiting, suspended, failed
}
public enum KeeperTimer: Hashable { case stage, heartbeat, retry }
public enum KeeperEvent {
    case start, stop, bluetoothReady, bluetoothUnavailable, connected, disconnected, failedToConnect
    case candidate(id: String, name: String, services: Set<String>)
    case services(Set<String>), characteristics(writer: Bool, notifier: Bool)
    case subscribed, writeSucceeded, writeFailed, notificationFailed
    case notification([UInt8], now: TimeInterval)
    case timer(KeeperTimer, now: TimeInterval)
    case sleep, wake, cleanupBeforeResume, panelBegin, panelEnd, panelFailed
}
public enum KeeperEffect: Equatable {
    case requestBluetooth, scan, stopScan, connect, discoverServices, discoverCommands, subscribe
    case write([UInt8]), disconnect, cancelAll, cancel(KeeperTimer), arm(KeeperTimer, TimeInterval)
    case log(String), heartbeatConfirmed
}

/// Pure reducer: never reads files, retains SN values, uses Bluetooth, or schedules work.
public struct KeeperEngine {
    public let targetID:String?
    public static let services: Set<String> = ["FF00", "FF10", "FEF5"]
    public static let initialize: [UInt8] = [0x18, 1, 1, 1]
    // Public SDK default, independently accepted by this user's device on 2026-12-01.
    public static let binding: [UInt8] = [0x0D,0x56,0x86,0xF5,0xEA,0x0A,0xCA,0x4D,0x76,0xAA,0x68,0x10,0x8A,0xFD,0x96,0x96,0xE9,0]
    public private(set) var phase: KeeperPhase = .stopped
    private var bindingReply = false
    private var heartbeatACK = false
    private var heartbeatReply = false
    private var lastHeartbeatSent: TimeInterval?
    private var heartbeatDeadline: TimeInterval?
    private var failures = 0
    public init(targetID:String?=nil) {self.targetID=targetID.flatMap{try? KeeperDeviceConfiguration(targetID:$0).targetID}}
    public var isRunning: Bool { phase != .stopped && phase != .failed }
    public var isConnected: Bool { phase == .ready || phase == .awaitingHeartbeat || phase == .panelBusy }
    private var approvedNames: Set<String> = []
    /// Only explicit, UTF-8-budgeted aliases may extend the fixed-name filter.
    /// Pinned UUID, required services and raw protocol suffix remain mandatory.
    public mutating func approveName(_ name: String) {
        guard !name.isEmpty, name.utf8.count <= 26,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return }
        approvedNames.insert(name + "\u{04}")
    }

    public func authorizes(_ packet: [UInt8]) -> Bool {
        switch phase {
        case .writingInit: return packet == Self.initialize
        case .writingBind: return packet == Self.binding
        case .awaitingHeartbeat: return packet == [0x16]
        default: return false
        }
    }
    public mutating func handle(_ event: KeeperEvent) -> [KeeperEffect] {
        if case .stop = event {
            phase = .stopped; resetSession(); failures = 0
            return [.cancelAll,.stopScan,.disconnect,.log("已停止；不会再扫描、重连或保活")]
        }
        if case .start = event {
            guard !isRunning else { return [] }
            guard targetID != nil else{return fatal("尚未配置设备白名单；请先使用本人确认的私有设备配置构建，不会请求蓝牙或自动匹配同名设备。")}
            phase = .waitingBluetooth; failures = 0; resetSession()
            return [.cancelAll,.requestBluetooth,.log("开始保持连接；仅连接固定设备")]
        }
        guard isRunning else { return [] }
        switch event {
        case .panelBegin:
            guard phase == .ready else { return [] }
            phase = .panelBusy
            return [.cancel(.heartbeat)]
        case .panelEnd:
            guard phase == .panelBusy else { return [] }
            phase = .ready
            return [.arm(.heartbeat,3)]
        case .panelFailed:
            guard phase == .panelBusy else { return [] }
            return beginDisconnect("面板命令超时或失败；先断开，避免迟到回复串到下一个请求")
        case .bluetoothUnavailable:
            guard phase != .suspended else { return [] }
            phase = .waitingBluetooth; resetSession()
            return [.cancelAll,.stopScan,.disconnect,.log("等待蓝牙开启或授权；不会忙循环重试")]
        case .bluetoothReady:
            guard phase == .waitingBluetooth else { return [] }
            return beginScan()
        case .sleep:
            phase = .suspended; resetSession()
            return [.cancelAll,.stopScan,.disconnect,.log("Mac休眠：暂停；唤醒后重新连接")]
        case .wake:
            guard phase == .suspended else { return [] }
            phase = .waitingBluetooth
            return [.requestBluetooth]
        case let .candidate(id,name,services):
            guard phase == .scanning, id.uppercased() == targetID,
                  (name.hasPrefix("小豹AI翻译棒录音版") || approvedNames.contains(name)), name.utf8.last == 4,
                  Self.services.isSubset(of: services) else { return [] }
            phase = .connecting
            return [.cancel(.stage),.stopScan,.connect,.arm(.stage,12),.log("发现固定翻译棒，正在连接")]
        case .connected:
            guard phase == .connecting else { return [] }
            phase = .discoveringServices
            return [.cancel(.stage),.discoverServices,.arm(.stage,10)]
        case let .services(services):
            guard phase == .discoveringServices else { return [] }
            guard Self.services.isSubset(of: services) else { return fatal("服务身份不匹配，已停止") }
            phase = .discoveringCommands
            return [.cancel(.stage),.discoverCommands,.arm(.stage,8)]
        case let .characteristics(writer,notifier):
            guard phase == .discoveringCommands else { return [] }
            guard writer && notifier else { return fatal("命令特征或权限不匹配，已停止") }
            phase = .subscribing
            return [.cancel(.stage),.subscribe,.arm(.stage,8)]
        case .subscribed:
            guard phase == .subscribing else { return [] }
            phase = .writingInit
            return [.cancel(.stage),.write(Self.initialize),.arm(.stage,8)]
        case .writeSucceeded:
            switch phase {
            case .writingInit:
                phase = .waitingBind
                return [.cancel(.stage),.arm(.stage,0.15)]
            case .writingBind:
                if bindingReply { return bindingComplete() }
                phase = .awaitingBinding
                return []
            case .awaitingHeartbeat:
                heartbeatACK = true
                return completeHeartbeatIfReady()
            default: return []
            }
        case let .notification(packet,now):
            if phase == .writingBind || phase == .awaitingBinding {
                guard packet.first == 0x0C else { return [] }
                guard packet.count == 2, packet[1] == 1 else {
                    return fatal("设备拒绝或无法确认绑定；已停止，不再提交默认码")
                }
                bindingReply = true
                if phase == .awaitingBinding { return bindingComplete() }
                return []
            }
            if packet == [0x24,1] {
                // SDK 2401 warns five seconds before sleep; its renewal is readLamp,
                // not a lamp mutation. The panel owns its own serialized renewal.
                if phase == .ready { return heartbeat(now: now, urgent: true) }
                if phase == .awaitingHeartbeat, let deadline = heartbeatDeadline, now + 3 < deadline {
                    heartbeatDeadline = now + 3
                    return [.cancel(.stage),.arm(.stage,3)]
                }
                return []
            }
            if phase == .awaitingHeartbeat && packet.first == 0x16 {
                guard packet.count == 2, packet[1] == 0 || packet[1] == 1 else {
                    return beginDisconnect("保活回复格式异常；将重连，不显示内容")
                }
                heartbeatReply = true
                return completeHeartbeatIfReady()
            }
            return []
        case .writeFailed, .notificationFailed:
            guard [.writingInit,.waitingBind,.writingBind,.awaitingBinding,.ready,.awaitingHeartbeat,.panelBusy,.subscribing].contains(phase) else { return [] }
            return beginDisconnect("命令通信失败，等待断开后重连")
        case .cleanupBeforeResume:
            guard phase == .scanning || phase == .waitingBluetooth else { return [] }
            return beginDisconnect("等待旧连接释放后恢复自动连接")
        case .failedToConnect:
            guard phase == .connecting || phase == .disconnecting else { return [] }
            return queueRetry("连接失败，将限速重试")
        case .disconnected:
            if phase == .waitingBluetooth || phase == .suspended || phase == .scanning || phase == .retryWaiting { return [] }
            return queueRetry("连接已断开，将自动重扫")
        case let .timer(kind,now):
            switch kind {
            case .heartbeat:
                guard phase == .ready else { return [] }
                if let last=lastHeartbeatSent,now-last<10 {
                    return [.arm(.heartbeat,10-(now-last))]
                }
                return heartbeat(now: now)
            case .retry:
                guard phase == .retryWaiting else { return [] }
                return beginScan()
            case .stage:
                if phase == .scanning { return queueRetry("暂未发现设备；若已休眠，请长按圆按钮") }
                if phase == .waitingBind {
                    phase = .writingBind; bindingReply = false
                    return [.write(Self.binding),.arm(.stage,15)]
                }
                if phase == .disconnecting { return fatal("未确认旧连接断开；已停止，避免重叠连接") }
                guard [.connecting,.discoveringServices,.discoveringCommands,.subscribing,.writingInit,.writingBind,.awaitingBinding,.awaitingHeartbeat].contains(phase) else { return [] }
                return beginDisconnect("连接或保活超时，等待断开后重连")
            }
        default: return []
        }
    }
    private mutating func resetSession() {
        bindingReply = false; heartbeatACK = false; heartbeatReply = false; lastHeartbeatSent = nil; heartbeatDeadline = nil
    }
    private mutating func beginScan() -> [KeeperEffect] {
        resetSession(); phase = .scanning
        return [.cancelAll,.scan,.arm(.stage,20),.log("扫描固定设备；完全休眠不广播时需按键唤醒")]
    }
    private mutating func bindingComplete() -> [KeeperEffect] {
        phase = .ready
        return [.cancel(.stage),.arm(.heartbeat,3),.log("设备已接受绑定；准备首次保活，不录音")]
    }
    private mutating func heartbeat(now: TimeInterval, urgent: Bool = false) -> [KeeperEffect] {
        if !urgent, let last = lastHeartbeatSent, now - last < 10 { return [] }
        let timeout: TimeInterval = urgent ? 3 : 10
        lastHeartbeatSent = now; heartbeatACK = false; heartbeatReply = false; phase = .awaitingHeartbeat
        heartbeatDeadline = now + timeout
        // SDK renews on sleep warning. Periodic readLamp is a conservative read-only
        // precaution, not an SDK periodic-timer claim; SN is information-only.
        return [.cancel(.heartbeat),.write([0x16]),.arm(.stage,timeout)]
    }
    private mutating func completeHeartbeatIfReady() -> [KeeperEffect] {
        guard heartbeatACK && heartbeatReply else { return [] }
        phase = .ready; failures = 0; heartbeatDeadline = nil
        return [.cancel(.stage),.heartbeatConfirmed,.arm(.heartbeat,60)]
    }
    private mutating func beginDisconnect(_ message: String) -> [KeeperEffect] {
        phase = .disconnecting; resetSession()
        return [.cancelAll,.stopScan,.disconnect,.arm(.stage,5),.log(message)]
    }
    private mutating func queueRetry(_ message: String) -> [KeeperEffect] {
        resetSession(); failures = min(failures + 1,6); phase = .retryWaiting
        let delay = min(3 * pow(2,Double(failures - 1)),30)
        return [.cancelAll,.stopScan,.arm(.retry,delay),.log("\(message)（\(Int(delay))秒后）")]
    }
    private mutating func fatal(_ message: String) -> [KeeperEffect] {
        phase = .failed; resetSession()
        return [.cancelAll,.stopScan,.disconnect,.log(message)]
    }
}
