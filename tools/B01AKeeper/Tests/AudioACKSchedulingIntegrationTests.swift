import XCTest
@testable import KeeperCore
final class AudioACKSchedulingIntegrationTests:XCTestCase {
 private func packet(_ index:Int)->[UInt8]{[UInt8(index%256)]+[UInt8](repeating:UInt8((index/19)%251),count:index%19==18 ? 18:19)}
 func testHealthyLiveCrosses65536WithFullACKsButNoPeriodicMissingRequests(){
  var r=AudioReceiver(packetSize:20,maxBytes:2_000_000,streaming:true,duplicateRecovery:.nackConfirmedRetransmission);r.begin()
  var lastNew=0.0,lastPartial=0.0,nextTick=0.25;var pending:[UInt8]?;var full=0,partials=0
  for i in 0..<66_000 {
   let now=Double(i+1)*0.01,result=r.ingest(packet(i));XCTAssertNil(result.failure)
   if result.acceptedBytes>0 || !result.verifiedBytes.isEmpty{lastNew=now}
   for ack in result.acknowledgements {
    if Array(ack.suffix(3)) == [255,255,224]{full+=1;pending=nil;XCTAssertEqual(r.acknowledgementForSubmission(ack),ack)}
    else{pending=ack}
   }
   if now>=nextTick {
    nextTick+=0.25
    if let ack=pending,PartialACKTiming.isDue(now:now,lastNewDataAt:lastNew,lastPartialAt:lastPartial){partials+=1;lastPartial=now;_=r.acknowledgementForSubmission(ack)}
   }
  }
  XCTAssertEqual(partials,0);XCTAssertEqual(full,66_000/19)
  XCTAssertEqual(r.pendingConflictCount,0);XCTAssertEqual(r.recoveredConflictCount,0)
  XCTAssertEqual(r.emittedBytes,(66_000/19)*360)
 }
 func testGenuineHoleFillsThreeGroupWindowThenQuietNACKRecoversAllWithoutDuplication(){
  var r=AudioReceiver(packetSize:20,maxBytes:4000,streaming:true);r.begin()
  var lastNew=0.0;var partial:[UInt8]=[]
  for i in 0..<57 where i != 5 {
   let now=Double(i+1)*0.01,result=r.ingest(packet(i));XCTAssertNil(result.failure)
   if result.acceptedBytes>0{lastNew=now};partial=result.ack!
  }
  XCTAssertEqual(r.emittedBytes,0);XCTAssertEqual(r.totalBytes,1080-19)
  for i in 0..<20 {let noise=r.ingest([200,0]);XCTAssertEqual(noise.acceptedBytes,0);XCTAssertNil(noise.failure);XCTAssertEqual(lastNew,0.57,accuracy:0.00001);_=i}
  XCTAssertFalse(PartialACKTiming.isDue(now:lastNew+0.49,lastNewDataAt:lastNew,lastPartialAt:0))
  XCTAssertTrue(PartialACKTiming.isDue(now:lastNew+0.51,lastNewDataAt:lastNew,lastPartialAt:0))
  let actual=r.acknowledgementForSubmission(partial);XCTAssertEqual(actual,[8,0,251,255,224]);r.acknowledgementSubmitted(actual)
  let restored=r.ingest(packet(5));XCTAssertNil(restored.failure);XCTAssertEqual(restored.acceptedBytes,19)
  XCTAssertEqual(restored.verifiedBytes.count,1080);XCTAssertEqual(r.totalBytes,1080);XCTAssertEqual(r.emittedBytes,1080)
 }
}
