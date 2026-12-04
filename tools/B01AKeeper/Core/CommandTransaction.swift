import Foundation

public enum PanelFailure: String, Error, Sendable, Equatable {
    case timeout, transport, refused, mismatch, cancelled, invalidInput, quarantined
    public var message: String {
        switch self {
        case .timeout: return "等待设备回复超时"
        case .transport: return "蓝牙操作失败"
        case .refused: return "设备明确拒绝请求"
        case .mismatch: return "设备回报值与请求值不同"
        case .cancelled: return "操作已取消或连接已变化"
        case .invalidInput: return "输入或当前设备能力不符合要求"
        case .quarantined: return "本会话该类回复未确认，已隔离；重连后才可重试"
        }
    }
}
public enum TransactionOutcome: Sendable, Equatable {
    case waiting, ignored, success(PanelReply), failure(PanelFailure)
}
/// Exactly one command. ATT and matching business reply are both mandatory, in either order.
/// Correlation across different transactions must additionally be enforced by the transport's UUID.
public struct CommandTransaction {
    public let command: PanelCommand
    private var acknowledged = false
    private var reply: PanelReply?
    private var done = false
    public init(command: PanelCommand) { self.command = command }
    public var attConfirmed:Bool { acknowledged }
    public mutating func acknowledge(success: Bool) -> TransactionOutcome {
        guard !done else { return .ignored }
        guard success else { done = true; return .failure(.transport) }
        acknowledged = true
        return complete()
    }
    public mutating func receive(_ bytes: [UInt8]) -> TransactionOutcome {
        guard !done, let parsed = DeviceProtocol.parse(bytes,for:command) else { return .ignored }
        if reply == nil { reply = parsed }
        return complete()
    }
    public mutating func timeout() -> TransactionOutcome {
        guard !done else { return .ignored }; done = true
        return .failure(.timeout)
    }
    public mutating func cancel() -> TransactionOutcome {
        guard !done else { return .ignored }; done = true
        return .failure(.cancelled)
    }
    private mutating func complete() -> TransactionOutcome {
        guard acknowledged, let reply = reply else { return .waiting }
        done = true
        if reply == .acknowledged(false) { return .failure(.refused) }
        switch (command,reply) {
        case let (.setVolume(wanted),.volume(actual)) where wanted != actual,
             let (.setSleep(wanted),.sleepSeconds(actual)) where wanted != actual,
             let (.setPacketSize(wanted),.packetSize(actual)) where wanted != actual:
            return .failure(.mismatch)
        case let (.setLamp(wanted),.lamp(actual)) where wanted != actual:
            return .failure(.mismatch)
        default: return .success(reply)
        }
    }
}
