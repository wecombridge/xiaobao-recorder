import XCTest
@testable import KeeperCore
final class AudioPacketDiagnosticTests:XCTestCase {
 func testLengthConflictReportsShapeAndDifferencesWithoutPayload(){
  var r=AudioReceiver(packetSize:20,maxBytes:2000,streaming:true);r.begin()
  _=r.ingest([4]+[UInt8](repeating:7,count:19))
  let d=r.packetDiagnostic(for:[4]+[UInt8](repeating:7,count:18),uptimeMillis:123).exportObject
  XCTAssertEqual(d["sequence"] as? Int,4);XCTAssertEqual(d["absolute_slot"] as? Int,4)
  XCTAssertEqual(d["slot_offset"] as? Int,4);XCTAssertEqual(d["raw_length"] as? Int,19)
  XCTAssertEqual(d["old_net_length"] as? Int,19);XCTAssertEqual(d["new_net_length"] as? Int,18)
  XCTAssertEqual(d["changed_bytes"] as? Int,0);XCTAssertEqual(d["length_delta"] as? Int,-1)
  XCTAssertEqual(d["first_seen_packet"] as? Int,1);XCTAssertEqual(d["observed_packet"] as? Int,2)
  XCTAssertNil(d["payload"]);XCTAssertNil(d["hash"]);XCTAssertNil(d["device_name"])
 }
 func testRingIsBoundedAndChronologicalAndResetOnlyForNewSession(){
  var r=AudioReceiver(packetSize:20);r.begin();var q=AudioPacketDiagnosticRing(capacity:2)
  for seq in 1...3 {q.append(r.packetDiagnostic(for:[UInt8(seq),1],uptimeMillis:seq))}
  XCTAssertEqual(q.exportObjects.compactMap{$0["sequence"] as? Int},[2,3])
  q.reset();XCTAssertTrue(q.exportObjects.isEmpty)
  for seq in 1...3 {q.append(r.packetDiagnostic(for:[UInt8(seq),1]))}
  XCTAssertEqual(q.exportObjects.count,2)
 }
 func testActualNACKMetadataDistinguishesWholeGroupRounds(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true,duplicateRecovery:.nackConfirmedRetransmission);r.begin()
  _=r.ingest([4]+[UInt8](repeating:0,count:19));_=r.ingest([4]+[UInt8](repeating:1,count:19))
  let a:[UInt8]=[8,0,0,0,0]
  let first=r.acknowledgementDiagnostic(a,id:1,uptimeMillis:1).exportObject
  XCTAssertEqual(first["inferred_round"] as? Int,1);XCTAssertEqual(first["inferred_ack_group_start_abs"] as? Int,0)
  r.acknowledgementSubmitted(a)
  for i in 0..<19{_=r.ingest([UInt8(i)]+[UInt8](repeating:2,count:i==18 ? 18:19))}
  XCTAssertEqual(r.acknowledgementDiagnostic(a,id:2).exportObject["inferred_round"] as? Int,2)
  XCTAssertEqual(r.packetDiagnostic(for:[4,2]).exportObject["recovery_phase"] as? Int,3)
 }
 func testDiagnosticReservationsClearWhenGroupDrainsOrBeginResets(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true);r.begin()
  for i in 0..<19{_=r.ingest([UInt8(i)]+[UInt8](repeating:0,count:i==18 ? 18:19))}
  XCTAssertNil(r.packetDiagnostic(for:[19,0]).exportObject["first_seen_packet"])
  r.begin();XCTAssertNil(r.packetDiagnostic(for:[4,0]).exportObject["first_seen_packet"])
 }
 func testDiagnosticsDoNotInventAnACKGroupForMalformedOrMisalignedACK(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true);r.begin()
  XCTAssertNil(r.acknowledgementDiagnostic([8],id:1).exportObject["ack_group_start"])
  XCTAssertNil(r.acknowledgementDiagnostic([8,250,0,0,0],id:2).exportObject["inferred_ack_group_start_abs"])
  for i in 0..<19{_=r.ingest([UInt8(i)]+[UInt8](repeating:0,count:i==18 ? 18:19))}
  XCTAssertNil(r.acknowledgementDiagnostic([8,1,0,0,0],id:3).exportObject["inferred_ack_group_start_abs"])
  XCTAssertEqual(r.acknowledgementDiagnostic([8,0,255,255,224],id:4).exportObject["inferred_ack_group_start_abs"] as? Int,0)
 }
 func testDifferentEqualLengthPayloadRecordsOnlyDifferenceCount(){
  var r=AudioReceiver(packetSize:20);r.begin();_=r.ingest([0]+[UInt8](repeating:7,count:19))
  let d=r.packetDiagnostic(for:[0]+[UInt8](repeating:8,count:19)).exportObject
  XCTAssertEqual(d["changed_bytes"] as? Int,19);XCTAssertEqual(d["length_delta"] as? Int,0)
  XCTAssertEqual(d["disposition"] as? Int,1)
  XCTAssertNil(AudioReceiver(packetSize:1).packetDiagnostic(for:[0]).exportObject["absolute_slot"])
 }
 func testMalformedOrOutOfWindowPacketDoesNotInventAbsoluteSlot(){
  var r=AudioReceiver(packetSize:20);r.begin()
  XCTAssertNil(r.packetDiagnostic(for:[]).exportObject["sequence"])
  XCTAssertNil(r.packetDiagnostic(for:[250,1]).exportObject["absolute_slot"])
  XCTAssertNil(r.packetDiagnostic(for:[250,1]).exportObject["old_net_length"])
 }
}
