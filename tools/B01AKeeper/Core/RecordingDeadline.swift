/// One non-extendable five-second host recording window, based on a monotonic clock.
public struct RecordingDeadline {
    private var deadline:Double?
    public init() {}
    /// Returns the initial timer delay once; later ACKs/notifications cannot rearm it.
    public mutating func start(now:Double)->Double? {
        guard deadline==nil,now.isFinite,now>=0 else{return nil}
        deadline=now+5;return 5
    }
    public func remaining(now:Double)->Double? {
        guard let end=deadline,now.isFinite else{return nil}
        return max(0,end-now)
    }
    public mutating func cancel() {deadline=nil}
}
