import Foundation
import OSLog
import KeeperCore

extension PanelCommand {
 var diagnosticRecordAction:Int? {if case .record(let action)=self{return Int(action.rawValue)};return nil}
}

private let controlLogger=Logger(subsystem:ApplicationIdentity.bundleIdentifier,category:"control")
extension KeeperModel {
 func traceControl(_ event:String,opcode:UInt8?=nil,urgent:Bool=false,success:Bool?=nil,recordAction:Int?=nil,declaredBytes:Int?=nil){
  let now=ProcessInfo.processInfo.systemUptime
  if event=="submit",opcode==0x16 {
   continuousSession?.lastKeepaliveAt=now
   if urgent{continuousSession?.sleepWarning.submitted(now:now)}
  }
  let owner:String
  switch writeOwner {case .none:owner="none";case .audio:owner="audio";case .battery:owner="battery";case .panel:owner="panel";case .keeper:owner="keeper"}
  let age=continuousSession?.sleepWarning.firstReceivedAt.map{max(0,now-$0)}
  guard let value=ControlDiagnostic(event:event,now:now,opcode:opcode,urgent:urgent,success:success,warningAge:age,writeOwner:owner,ackDepth:audioACKs.count,recordAction:recordAction,declaredBytes:declaredBytes,startConfirmed:continuousSession?.startAccepted,sessionSeen:continuousSession == nil ? nil:audioSawSession,pendingConflicts:audioReceiver?.pendingConflictCount,recoveredConflicts:audioReceiver?.recoveredConflictCount,ackGroups:Set(audioACKs.compactMap{$0.count==5 ? $0[1]:nil}).count,receivedBytes:audioReceiver?.totalBytes,verifiedBytes:audioReceiver?.emittedBytes,conflictGroup:audioReceiver?.firstConflictGroupIndex,lastRecoveredGroup:audioReceiver?.lastRecoveredGroupIndex) else{return}
  storeControlDiagnostic(value)
 }
 func storeControlDiagnostic(_ value:ControlDiagnostic){
  controlDiagnostics.append(value)
  if controlDiagnostics.count>64{controlDiagnostics.removeFirst(controlDiagnostics.count-64)}
  guard let data=try? JSONSerialization.data(withJSONObject:value.exportObject,options:.sortedKeys),let text=String(data:data,encoding:.utf8) else{return}
  // Notice persists only the whitelisted metadata; never NSError descriptions,
  // userInfo, serials, names, payload, or audio. Also available in GUI export.
  controlLogger.notice("CONTROL_TRACE \(text,privacy:.public)")
  if CommandLine.arguments.contains("--connect-readonly") || CommandLine.arguments.contains("--authorized-audio-test"){print("CONTROL_TRACE "+text);fflush(stdout)}
 }
 func traceConnectionEnded(event:String,error:Error?){
  let now=ProcessInfo.processInfo.systemUptime
  let requested=requestedDisconnectTarget==target.map{ObjectIdentifier($0)} && requestedDisconnectAt.map{now-$0>=0}==true
  let e=error as NSError?
  if let value=ControlDiagnostic(event:event,now:now,errorDomain:e?.domain,errorCode:e?.code,appRequested:requested){storeControlDiagnostic(value)}
 }
}
