/// A first-conflict deadline checked by the independent controller tick, even
/// when no more packets arrive. Retransmissions never renew this deadline.
public struct ReceiverRecoveryWindow:Sendable {
 public private(set) var deadline:Double?
 public init(){}
 @discardableResult public mutating func observe(pending:Int,now:Double)->Bool {
  guard pending>=0,now.isFinite,now>=0 else{return false}
  if let deadline=deadline,now>=deadline{return false}
  if pending==0{deadline=nil}
  else if deadline==nil{deadline=now+5}
  return true
 }
 public func expired(now:Double)->Bool {guard now.isFinite,now>=0,let deadline=deadline else{return false};return now>=deadline}
}
