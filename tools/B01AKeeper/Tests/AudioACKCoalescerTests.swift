import XCTest
import KeeperCore
final class AudioACKCoalescerTests:XCTestCase {
 func testUpdatingSameUnsubmittedGroupDoesNotConsumeMoreQueueSlots(){
  var q=[[UInt8]]()
  for n in 0..<1000 {
   let p:[UInt8]=[8,33,UInt8(n%256),UInt8((n/2)%256),0]
   switch AudioACKCoalescer.decide(packet:p,queued:q) {
   case .append:q.append(p)
   case .replace(let i):q[i]=p
   case .duplicate:break
   default:XCTFail("one group's bitmap updates must not overflow")
   }
   XCTAssertEqual(q.count,1)
  }
 }
 func testFullQueueStillAcceptsFreshBitmapForExistingGroupButNotThirteenthGroup(){
  let q=(0..<12).map{[UInt8(8),UInt8($0),UInt8(128),0,0]}
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[8,5,0,0,0],queued:q),.replace(5))
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[8,12,128,0,0],queued:q),.overflow)
  XCTAssertEqual(AudioACKCoalescer.decide(packet:q[5],queued:q),.duplicate)
 }
 func testNegativeBitmapReplacesOldPositiveBitsWithoutORing(){
  let old:[UInt8]=[8,33,255,255,224],nack:[UInt8]=[8,33,191,255,224]
  XCTAssertEqual(AudioACKCoalescer.decide(packet:nack,queued:[old]),.replace(0))
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[8,52,128,0,0],queued:[old]),.append)
 }
 func testReplacementKeepsFIFOPositionAndPartialCanAdvanceToFull(){
  var q:[[UInt8]]=[[8,0,128,0,0],[8,19,64,0,0],[8,38,32,0,0]]
  let full:[UInt8]=[8,19,255,255,224]
  switch AudioACKCoalescer.decide(packet:full,queued:q){
  case .replace(let index):q[index]=full
  default:XCTFail("same group's newer full state must replace in place")
  }
  XCTAssertEqual(q,[[8,0,128,0,0],full,[8,38,32,0,0]])
 }
 func testMalformedInputNeverSchedules(){
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[8,0],queued:[]),.invalid)
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[9,0,0,0,0],queued:[]),.invalid)
  XCTAssertEqual(AudioACKCoalescer.decide(packet:[8,0,0,0,0],queued:[[8]]),.invalid)
 }
}
