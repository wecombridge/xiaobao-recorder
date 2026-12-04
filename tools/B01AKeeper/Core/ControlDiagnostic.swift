import Foundation

/// Strict metadata schema: no payload, SN, name, NSError description or userInfo.
public struct ControlDiagnostic:Sendable {
 private let values:[String:TraceValue]
 public enum TraceValue:Sendable {case number(Int),flag(Bool),text(String)}
 public init?(event:String,now:Double,opcode:UInt8?=nil,urgent:Bool=false,success:Bool?=nil,warningAge:Double?=nil,writeOwner:String?=nil,ackDepth:Int?=nil,errorDomain:String?=nil,errorCode:Int?=nil,appRequested:Bool?=nil,recordAction:Int?=nil,declaredBytes:Int?=nil,startConfirmed:Bool?=nil,sessionSeen:Bool?=nil,pendingConflicts:Int?=nil,recoveredConflicts:Int?=nil,ackGroups:Int?=nil,receivedBytes:Int?=nil,verifiedBytes:Int?=nil,conflictGroup:Int?=nil,lastRecoveredGroup:Int?=nil){
  let events:Set<String>=["receiver_recovery_started","receiver_recovered","receive","queued","submit","complete","blocked","warning_blocked_started","sleep_warning","sleep_warning_late","disconnected","connect_failed","disconnect_requested","engine_keepalive_complete"]
  guard events.contains(event),now.isFinite,now>=0,now<Double(Int.max/1000) else{return nil}
  var o:[String:TraceValue]=["event":.text(event),"uptime_ms":.number(Int(now*1000)),"urgent":.flag(urgent)]
  if let opcode{o["opcode"] = .number(Int(opcode))}
  if let success{o["success"] = .flag(success)}
  if let age=warningAge,age.isFinite,age>=0,age<Double(Int.max/1000){o["warning_age_ms"] = .number(Int(age*1000))}
  if let owner=writeOwner,["none","audio","battery","panel","keeper"].contains(owner){o["write_owner"] = .text(owner)}
  if let depth=ackDepth,depth>=0,depth<=24{o["ack_depth"] = .number(depth)}
  if let domain=errorDomain,!domain.isEmpty,domain.utf8.count<=64,domain.utf8.allSatisfy({(65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||[45,46,95].contains($0)}){o["error_domain"] = .text(domain)}
  if let code=errorCode{o["error_code"] = .number(code)}
  if let requested=appRequested{o["app_requested_disconnect"] = .flag(requested)}
  if let action=recordAction,(0...6).contains(action){o["record_action"] = .number(action)}
  if let bytes=declaredBytes,bytes>=0,UInt64(bytes)<=UInt64(UInt32.max){o["declared_net_bytes"] = .number(bytes)}
  if let start=startConfirmed{o["start_confirmed"] = .flag(start)}
  if let seen=sessionSeen{o["audio_session_seen"] = .flag(seen)}
  if let pending=pendingConflicts,(0...57).contains(pending){o["pending_conflicts"] = .number(pending)}
  if let recovered=recoveredConflicts,recovered>=0{o["recovered_conflicts"] = .number(recovered)}
  if let groups=ackGroups,(0...12).contains(groups){o["ack_groups"] = .number(groups)}
  for (key,value) in [("receiver_received_bytes",receivedBytes),("receiver_verified_bytes",verifiedBytes),("conflict_group",conflictGroup),("last_recovered_group",lastRecoveredGroup)] {
   if let value=value,value>=0,value<=Int(UInt32.max){o[key] = .number(value)}
  }
  values=o
 }
 public var exportObject:[String:Any]{values.mapValues{switch $0{case .number(let n):return n;case .flag(let b):return b;case .text(let s):return s}}}
}
