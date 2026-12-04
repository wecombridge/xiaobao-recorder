import Foundation
import OSLog
import KeeperCore
private let recordingFailureLogger=Logger(subsystem:ApplicationIdentity.bundleIdentifier,category:"recording_failure")
extension KeeperModel {
 func captureRecordingFailure(_ code:RecordingFailureCode,error:Error?=nil,packetLength:Int?=nil,sequence:Int?=nil,receiverFailure:String?=nil){
  guard continuousSession != nil,recordingFailure.first==nil else{return}
  let e=error as NSError?
  guard let fault=RecordingFailure(now:ProcessInfo.processInfo.systemUptime,code:code,packetLength:packetLength,sequence:sequence,expectedSequence:audioReceiver?.expectedSequence,observedPackets:audioReceiver?.observedNotificationCount,acceptedPackets:audioReceiver?.acceptedNotificationCount,receivedBytes:audioReceiver?.totalBytes,verifiedBytes:audioReceiver?.emittedBytes,errorDomain:e?.domain,errorCode:e?.code,receiverFailure:receiverFailure,scopeFailure:continuousSession?.scope.failure?.rawValue,ackDepth:audioACKs.count,ackGroups:Set(audioACKs.compactMap{$0.count==5 ? $0[1]:nil}).count),recordingFailure.capture(fault) else{return}
  guard let data=try? JSONSerialization.data(withJSONObject:fault.exportObject,options:.sortedKeys),let text=String(data:data,encoding:.utf8) else{return}
  // This schema has only whitelisted codes, numbers and safe NSError domain.
  // Never error descriptions, data/userInfo, names, SN, or audio bytes.
  recordingFailureLogger.notice("RECORDING_FIRST_FAULT \(text,privacy:.public)")
  if CommandLine.arguments.contains("--connect-readonly") || CommandLine.arguments.contains("--authorized-audio-test"){print("RECORDING_FIRST_FAULT "+text);fflush(stdout)}
 }
}
