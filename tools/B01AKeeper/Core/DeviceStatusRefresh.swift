/// Bounded read-only refresh scheduling. Transport serialization belongs to the caller.
public struct DeviceStatusRefresh {
    public enum Action:Equatable {case battery,initialStatus,dynamicStatus}
    private var batteryAttempt:Double?,statusAttempt:Double?,observed:Double?
    private var initialPending=true
    public init() {}
    public mutating func reset() {self=Self()}
    public mutating func next(now:Double,canPoll:Bool,batteryAvailable:Bool)->Action? {
        guard now.isFinite,canPoll else{return nil}
        if let previous=observed,now<previous {
            if batteryAttempt != nil {batteryAttempt=now}
            if statusAttempt != nil {statusAttempt=now}
        }
        observed=now
        if batteryAvailable,batteryAttempt.map({now-$0>=30}) ?? true {
            batteryAttempt=now;return .battery
        }
        if initialPending {initialPending=false;statusAttempt=now;return .initialStatus}
        if let previous=statusAttempt,now-previous>=60 {statusAttempt=now;return .dynamicStatus}
        return nil
    }
}
