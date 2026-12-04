/// Independent facts about a self-test and restoration of the original settings.
/// Restoration alone is never evidence that the self-test passed.
public struct SelfTestOutcome: Sendable, Equatable {
    public enum Primary: String, Sendable {
        case notRun, running, passed, failed, cancelled
    }

    public enum Restore: String, Sendable {
        case notNeeded, pending, confirmed, unconfirmed
    }

    public private(set) var primary: Primary
    public private(set) var restore: Restore

    public init() {
        primary = .notRun
        restore = .notNeeded
    }

    /// Starts a new round, discarding the preceding round's outcome.
    public mutating func begin() {
        primary = .running
        restore = .notNeeded
    }

    public mutating func markPrimaryFailed() {
        primary = .failed
    }

    /// Call only after every primary check AND original-value readback succeeded.
    /// A late callback cannot overwrite a failed, cancelled, or unstarted round.
    public mutating func completePrimarySuccessfully() {
        guard primary == .running else { return }
        primary = .passed
        restore = .confirmed
    }

    public mutating func beginRestore() {
        restore = .pending
    }

    /// Records restoration readback only; it never changes the primary outcome.
    public mutating func completeRestore(success: Bool) {
        restore = success ? .confirmed : .unconfirmed
    }

    public mutating func cancel(hasPendingRestore: Bool) {
        if primary != .failed { primary = .cancelled }
        if hasPendingRestore {
            restore = .pending
        } else if restore == .pending {
            // Stopping work is not proof that the original values were restored.
            restore = .unconfirmed
        }
    }

    public var featureStatus: String {
        switch restore {
        case .pending: return "恢复中"
        case .unconfirmed: return "恢复未确认"
        case .confirmed: return primary == .passed ? "已验证" : "已恢复"
        case .notNeeded:
            switch primary {
            case .notRun: return "未验证"
            case .running: return "验证中"
            case .passed: return "未验证"
            case .failed: return "未通过"
            case .cancelled: return "已取消"
            }
        }
    }

    public var message: String {
        let primaryMessage: String
        switch primary {
        case .notRun: primaryMessage = "尚未运行自测"
        case .running: primaryMessage = "自测进行中"
        case .passed: primaryMessage = "自测全部通过"
        case .failed: primaryMessage = "自测未全部通过"
        case .cancelled: primaryMessage = "自测已取消"
        }
        switch restore {
        case .notNeeded: return primaryMessage
        case .pending: return primaryMessage + "，原值恢复中"
        case .unconfirmed: return primaryMessage + "，原值恢复未确认"
        case .confirmed:
            if primary == .failed { return "自测未全部通过，但原值已恢复" }
            return primaryMessage + "，原值已恢复"
        }
    }
}
