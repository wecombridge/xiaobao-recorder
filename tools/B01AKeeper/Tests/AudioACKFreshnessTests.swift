import XCTest
@testable import KeeperCore
final class AudioACKFreshnessTests:XCTestCase {
 func testRealStaleSnapshotThreeSlotsMustReflectElevenAlreadyReceivedAtSubmission(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true);r.begin()
  var old:[UInt8]=[]
  for i in 0..<3{old=r.ingest([UInt8(i)]+[UInt8](repeating:0,count:19)).ack!}
  XCTAssertEqual(old,[8,0,224,0,0])
  for i in 3..<11{_=r.ingest([UInt8(i)]+[UInt8](repeating:0,count:19))}
  XCTAssertEqual(r.totalBytes,209)
  XCTAssertEqual(r.acknowledgementForSubmission(old),[8,0,255,224,0])
  XCTAssertEqual(r.totalBytes,209);XCTAssertEqual(r.emittedBytes,0)
 }
 func testCurrentSnapshotIsNotAnORAndNeverClaimsUnreceivedBytes(){
  var r=AudioReceiver(packetSize:20);r.begin();_=r.ingest([5]+[UInt8](repeating:1,count:19))
  XCTAssertEqual(r.acknowledgementForSubmission([8,0,255,255,224]),[8,0,4,0,0])
 }
 func testQuarantineStillClearsWholeGroupAndDoesNotOpenEpochWhenRefreshed(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true,duplicateRecovery:.nackConfirmedRetransmission);r.begin()
  _=r.ingest([5]+[UInt8](repeating:1,count:19));_=r.ingest([5]+[UInt8](repeating:2,count:19))
  XCTAssertEqual(r.acknowledgementForSubmission([8,0,255,255,224]),[8,0,0,0,0])
  XCTAssertTrue(r.recoveryACKNeeded)
 }
 func testCompletedOtherMalformedAndInactiveAcknowledgementsStayUntouched(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true);r.begin()
  let full:[UInt8]=[8,0,255,255,224]
  for i in 0..<19{_=r.ingest([UInt8(i)]+[UInt8](repeating:0,count:i==18 ? 18:19))}
  XCTAssertEqual(r.acknowledgementForSubmission(full),full)
  let future:[UInt8]=[8,38,128,0,0];XCTAssertEqual(r.acknowledgementForSubmission(future),future)
  XCTAssertEqual(r.acknowledgementForSubmission([8]),[8])
  let idle=AudioReceiver(packetSize:20);XCTAssertEqual(idle.acknowledgementForSubmission(full),full)
 }
}
