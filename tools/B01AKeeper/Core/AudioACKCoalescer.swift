/// An ACK bitmap is the latest state of one group, not a transaction history.
/// Only unsubmitted entries are replaceable. The caller retains the real ATT owner.
public enum AudioACKCoalescer {
 public enum Decision:Equatable {case append,replace(Int),duplicate,invalid,overflow}
 public static let maxQueuedGroups=12
 public static func decide(packet:[UInt8],queued:[[UInt8]])->Decision {
  func valid(_ p:[UInt8])->Bool {p.count==5 && p.first==8}
  guard valid(packet),queued.allSatisfy(valid) else{return .invalid}
  guard queued.count<=maxQueuedGroups else{return .overflow}
  if let index=queued.firstIndex(where:{$0[1]==packet[1]}) {
   return queued[index]==packet ? .duplicate:.replace(index)
  }
  return queued.count<maxQueuedGroups ? .append:.overflow
 }
}
