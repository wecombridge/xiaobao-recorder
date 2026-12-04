/// Per-user-start attribution and timing only. This does not prove physical microphone origin.
/// Call with a monotonic clock, after matching typed command transactions complete.
public struct RecordingFlowScope:Sendable {
    public enum Phase:String,Sendable,Equatable {case idle,preparing,entered,starting,recording,draining,finished,cancelled,failed}
    public enum Failure:String,Sendable,Equatable {case invalidClock,invalidLength,ambiguousSession,ambiguousLength}
    public enum SessionStart:Sendable,Equatable {case ignored,accepted,duplicateBeforeData,ambiguous}
    public enum LiveEvidence:String,Sendable,Equatable {case noData,insufficientEvidence,sustainedBeforeEnd,onlyAfterEnd}
    public private(set) var phase:Phase = .idle
    public private(set) var failure:Failure?
    public private(set) var receivedBytes=0
    public private(set) var liveWindowCount=0
    public private(set) var preEndBytes=0
    public private(set) var expectedBytes:Int?
    public private(set) var startSubmittedAt:Double?
    public private(set) var stopSubmittedAt:Double?
    public private(set) var firstPacketAt:Double?
    public private(set) var firstLengthAt:Double?
    public private(set) var micStopConfirmed=false
    private var lastTime:Double?
    private var entered=false,startAccepted=false,session=false
    private var lastPreEndBucket:Int?

    public init() {}
    public var mayPersist:Bool {active && startAccepted && session}
    private var active:Bool {phase != .idle && phase != .finished && phase != .cancelled && phase != .failed}
    public var liveEvidence:LiveEvidence {
        guard receivedBytes>0 else{return .noData}
        guard startAccepted else{return .insufficientEvidence}
        if liveWindowCount>=3,preEndBytes>=1080{return .sustainedBeforeEnd}
        if preEndBytes==0,stopSubmittedAt != nil || firstLengthAt != nil{return .onlyAfterEnd}
        return .insufficientEvidence
    }
    @discardableResult
    public mutating func authorize(now:Double)->Bool {
        guard !active,now.isFinite,now>=0 else{return false}
        self=Self();phase = .preparing;lastTime=now;return true
    }
    @discardableResult
    public mutating func enterConfirmed(now:Double)->Bool {
        guard phase == .preparing,time(now) else{return false}
        entered=true;phase = .entered;return true
    }
    @discardableResult
    public mutating func startSubmitted(now:Double)->Bool {
        guard phase == .entered,entered,time(now) else{return false}
        startSubmittedAt=now;phase = .starting;return true
    }
    @discardableResult
    public mutating func startConfirmed(now:Double)->Bool {
        guard active,entered,startSubmittedAt != nil,stopSubmittedAt==nil,time(now) else{return false}
        startAccepted=true
        if firstLengthAt==nil{phase = .recording}
        return true
    }
    public mutating func sessionStarted(now:Double)->SessionStart {
        guard active,entered,startSubmittedAt != nil,time(now) else{return .ignored}
        if session {
            if receivedBytes==0{return .duplicateBeforeData}
            fail(.ambiguousSession);return .ambiguous
        }
        session=true;return .accepted
    }
    /// Count only NEW net bytes accepted by the sequence receiver, not duplicate notifications.
    @discardableResult
    public mutating func packet(netBytes:Int,now:Double)->Bool {
        guard active,entered,startSubmittedAt != nil,session,netBytes>0,time(now) else{return false}
        guard netBytes<=Int(UInt32.max)-receivedBytes,
              expectedBytes.map({netBytes <= $0-receivedBytes}) ?? true else{fail(.invalidLength);return false}
        receivedBytes+=netBytes
        if firstPacketAt==nil{firstPacketAt=now}
        let beforeStop=stopSubmittedAt.map{now<$0} ?? true
        let beforeLength=firstLengthAt.map{now<$0} ?? true
        if beforeStop && beforeLength,let start=startSubmittedAt {
            preEndBytes+=netBytes
            let bucket=Int(min(1_000_000_000,max(0,(now-start).rounded(.down))))
            if lastPreEndBucket != bucket {liveWindowCount=min(3,liveWindowCount+1);lastPreEndBucket=bucket}
        }
        return true
    }
    @discardableResult
    public mutating func lengthReceived(_ count:Int,now:Double)->Bool {
        guard active,entered,startSubmittedAt != nil,time(now) else{return false}
        guard count>=receivedBytes,count<=Int(UInt32.max) else{fail(.invalidLength);return false}
        if let previous=expectedBytes,previous != count{fail(.ambiguousLength);return false}
        expectedBytes=count
        if firstLengthAt==nil{firstLengthAt=now}
        phase = .draining;return true
    }
    @discardableResult
    public mutating func stopSubmitted(now:Double)->Bool {
        guard active,time(now) else{return false}
        if stopSubmittedAt==nil{stopSubmittedAt=now}
        phase = .draining;return true
    }
    @discardableResult
    public mutating func stopConfirmed(now:Double)->Bool {
        guard active,stopSubmittedAt != nil,time(now) else{return false}
        micStopConfirmed=true;phase = .draining;return true
    }
    public mutating func finish(now:Double) {
        guard active,time(now) else{return}
        phase = .finished
    }
    public mutating func cancel() {phase = .cancelled}
    private mutating func time(_ now:Double)->Bool {
        guard now.isFinite,now>=0,lastTime.map({now >= $0}) ?? true else{fail(.invalidClock);return false}
        lastTime=now;return true
    }
    private mutating func fail(_ value:Failure) {failure=value;phase = .failed}
}
