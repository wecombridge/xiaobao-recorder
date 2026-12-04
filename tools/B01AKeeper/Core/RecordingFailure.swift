/// A first-fault snapshot, not a success certificate. No payload/string error text.
public enum RecordingFailureCode:String,Sendable {
 case unclassified="unclassified",receiverValidation="receiver_validation",scopeValidation="scope_validation",receiverRecoveryTimeout="receiver_recovery_timeout"
 case audioACKWrite="audio_ack_write",audioNotification="audio_notification",audioSubscription="audio_subscription"
 case ackBacklog="ack_backlog",duplicateSession="duplicate_session",frameAlignment="frame_alignment"
 case archiveAdmission="archive_admission",codecOrWrite="codec_or_write",controlConfirmation="control_confirmation"
 case receiveStall="receive_stall",startHandshake="start_handshake",stopUnconfirmed="stop_unconfirmed",exitUnconfirmed="exit_unconfirmed"
}
public struct RecordingFailure:Sendable {
 private enum Value:Sendable {case number(Int),text(String)}
 private let values:[String:Value]
 public var exportObject:[String:Any]{values.mapValues{v in switch v {case .number(let n):return n as Any;case .text(let s):return s as Any}}}
 public init?(now:Double,code:RecordingFailureCode,packetLength:Int?=nil,sequence:Int?=nil,expectedSequence:Int?=nil,observedPackets:Int?=nil,acceptedPackets:Int?=nil,receivedBytes:Int?=nil,verifiedBytes:Int?=nil,errorDomain:String?=nil,errorCode:Int?=nil,receiverFailure:String?=nil,scopeFailure:String?=nil,ackDepth:Int?=nil,ackGroups:Int?=nil){
  guard now.isFinite,now>=0,now<Double(Int.max/1000) else{return nil}
  var v:[String:Value]=["uptime_ms":.number(Int(now*1000)),"code":.text(code.rawValue)]
  for (key,n) in [("packet_length",packetLength),("sequence",sequence),("expected_sequence",expectedSequence),("observed_packets",observedPackets),("accepted_packets",acceptedPackets),("received_net_bytes",receivedBytes),("verified_net_bytes",verifiedBytes)] {
   guard let n=n,n>=0 else{continue}
   if ["sequence","expected_sequence"].contains(key),n>255{continue}
   if key=="packet_length",n>65_536{continue}
   v[key] = .number(n)
  }
  if let domain=errorDomain,!domain.isEmpty,domain.utf8.count<=64,domain.utf8.allSatisfy({(65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||[45,46,95].contains($0)}){v["error_domain"] = .text(domain)}
  if let code=errorCode{v["error_code"] = .number(code)}
  if let error=receiverFailure,["invalidState","invalidConfiguration","invalidPacket","conflictingDuplicate","capacityExceeded","incomplete","lengthMismatch"].contains(error){v["receiver_failure"] = .text(error)}
  if let error=scopeFailure,["invalidClock","invalidLength","ambiguousSession","ambiguousLength"].contains(error){v["scope_failure"] = .text(error)}
  if let depth=ackDepth,(0...12).contains(depth){v["ack_queue_depth"] = .number(depth)}
  if let groups=ackGroups,(0...12).contains(groups){v["ack_unique_groups"] = .number(groups)}
  values=v
 }
}
public struct RecordingFailureState:Sendable {
 public private(set) var first:RecordingFailure?
 public init(){}
 @discardableResult public mutating func capture(_ fault:RecordingFailure)->Bool {guard first==nil else{return false};first=fault;return true}
 public mutating func beginNewSession(){first=nil}
}
