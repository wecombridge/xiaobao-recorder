import Foundation

/// SDK 0x2401 announces sleep in five seconds. Track the first warning, not a
/// ten-second periodic-query throttle. A missed deadline is evidence, not consent
/// to stop recording, clear an ATT barrier, or mutate the device sleep setting.
public struct SleepWarningWindow:Sendable {
 public private(set) var firstReceivedAt:Double?
 public private(set) var submittedAt:Double?
 private var queued=false,reportedLate=false
 public init(){}
 public var needsEnqueue:Bool{firstReceivedAt != nil && !queued}
 public var submitDelay:Double?{guard let first=firstReceivedAt,let sent=submittedAt else{return nil};return sent-first}
 @discardableResult public mutating func receive(now:Double)->Bool {
  guard now.isFinite,now>=0,firstReceivedAt==nil else{return false}
  firstReceivedAt=now;return true
 }
 @discardableResult public mutating func markQueued()->Bool {
  guard needsEnqueue else{return false};queued=true;return true
 }
 @discardableResult public mutating func submitted(now:Double)->Bool {
  guard let first=firstReceivedAt,queued,submittedAt==nil,now.isFinite,now>=first else{return false}
  submittedAt=now;return true
 }
 @discardableResult public mutating func noteDeadlineMiss(now:Double)->Bool {
  guard let first=firstReceivedAt,submittedAt==nil,!reportedLate,now.isFinite,now-first>=5 else{return false}
  reportedLate=true;return true
 }
 public mutating func complete(){self=Self()}
}
