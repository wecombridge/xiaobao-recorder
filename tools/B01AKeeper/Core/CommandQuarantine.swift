/// Never reuse an unanswered read's business-reply opcode in the same connection.
/// The ATT write must already be confirmed; writes, identity SN and the shared
/// SDK sleep-renewal opcode 0x16 never qualify. Their timeout must end the link.
public struct CommandQuarantine {
    private var blocked:Set<UInt8>=[]
    public init() {}
    public mutating func isolate(_ command:PanelCommand,attConfirmed:Bool)->Bool {
        guard attConfirmed,!command.isMutation,command != .readSN,command.expectedOpcode != 0x16 else{return false}
        blocked.insert(command.expectedOpcode);return true
    }
    public func allows(_ command:PanelCommand)->Bool {!blocked.contains(command.expectedOpcode)}
    public func allowsVerifiedMutation(_ write:PanelCommand,readback:PanelCommand)->Bool {
        allows(write) && allows(readback)
    }
    public mutating func clear() {blocked.removeAll()}
}
