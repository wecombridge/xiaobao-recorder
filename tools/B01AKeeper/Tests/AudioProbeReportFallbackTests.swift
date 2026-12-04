import Foundation
import XCTest
import KeeperCore
final class AudioProbeReportFallbackTests:XCTestCase {
 func testCompleteLargeMetadataReportHasLosslessSingleLineFallback()throws {
  let row=AudioBoundaryDiagnostic(kind:.packet,numbers:["observed_packet":65635,"absolute_slot":65611,"received_net_bytes":1243497,"verified_net_bytes":1243080,"raw_length":20,"old_net_length":19,"changed_bytes":19,"sequence":86,"expected_sequence":71,"uptime_ms":1595851546]).exportObject
  let original:[String:Any]=["schema":1,"packet_boundary_window":Array(repeating:row,count:512),"reason":"recording_ended\nwithout completion"]
  let data=try JSONSerialization.data(withJSONObject:original,options:[.prettyPrinted,.sortedKeys]);XCTAssertGreaterThan(data.count,65536)
  let line=try XCTUnwrap(AudioProbeReportFallback.line(for:data));XCTAssertTrue(line.hasPrefix("AUDIO_PROBE_REPORT_FALLBACK "));XCTAssertFalse(line.contains("\n"))
  let restored=try JSONSerialization.jsonObject(with:Data(line.dropFirst("AUDIO_PROBE_REPORT_FALLBACK ".count).utf8)) as! [String:Any]
  XCTAssertEqual((restored["packet_boundary_window"] as? [[String:Any]])?.count,512)
  XCTAssertEqual(restored["reason"] as? String,original["reason"] as? String)
 }
 func testMalformedOversizedAndNonobjectReportsDoNotCreateUnboundedFallback(){
  XCTAssertNil(AudioProbeReportFallback.line(for:Data([0])))
  XCTAssertNil(AudioProbeReportFallback.line(for:Data("[]".utf8)))
  XCTAssertNil(AudioProbeReportFallback.line(for:Data(repeating:0,count:1_048_577)))
 }
}
