/// Sleep warnings may accelerate only the SDK's single-byte readLamp probe.
public enum PanelWritePriority: Sendable, Equatable {
    case normal, sleepWarning
    public func allows(_ command:PanelCommand?)->Bool {
        self == .normal || command == .readLamp
    }
}

/// Scheduling decisions only: callers must retain the real ATT owner barrier.
public enum WritePriority {
    /// Give every not-yet-submitted panel job one ATT opportunity. Once submitted,
    /// ACKs resume immediately, without waiting for the panel business reply.
    public static func allowsAudioACK(recording:Bool,stopping:Bool,panelNeedsWrite:Bool)->Bool {
        recording && !panelNeedsWrite
    }
    public static func panelRank(command:PanelCommand?,priority:PanelWritePriority)->Int {
        if command == .record(.stop) || command == .record(.exit) {return 2}
        return priority == .sleepWarning && priority.allows(command) ? 1 : 0
    }
    public static func shouldDeferActive(started:Bool,activeRank:Int,incomingRank:Int)->Bool {
        !started && incomingRank > activeRank
    }
    /// `front` changes ordering only within a priority class.
    public static func insertionIndex(ranks:[Int],incoming:Int,front:Bool)->Int {
        ranks.firstIndex(where:{front ? $0 <= incoming : $0 < incoming}) ?? ranks.count
    }
}
