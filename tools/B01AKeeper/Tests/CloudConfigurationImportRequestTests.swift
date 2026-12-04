import XCTest
import KeeperCore
final class CloudConfigurationImportRequestTests:XCTestCase {
 func testOnlyExplicitLocalImportModeWithConsentIsAccepted()throws{
  let r=try XCTUnwrap(CloudConfigurationImportRequest.parse(["--configure-ai-from-file","/tmp/private-config.json","--confirm-local-ai-configuration"]))
  XCTAssertEqual(r.fileURL.path,"/tmp/private-config.json")
  XCTAssertNil(try CloudConfigurationImportRequest.parse([]))
  XCTAssertNil(try CloudConfigurationImportRequest.parse(["--smoke-test"]))
 }
 func testMissingConsentAndMixedHardwareOrCloudExecutionAreRejected(){
  for a in [["--configure-ai-from-file"],["--configure-ai-from-file","/tmp/p.json"],["--configure-ai-from-file","relative.json","--confirm-local-ai-configuration"],["--configure-ai-from-file","https://attacker.test/private","--confirm-local-ai-configuration"],["--configure-ai-from-file","/tmp/p.json","--confirm-local-ai-configuration","--connect-readonly"],["--configure-ai-from-file","/tmp/p.json","--confirm-local-ai-configuration","--authorized-audio-test"],["--configure-ai-from-file","/tmp/p.json","--confirm-local-ai-configuration","--smoke-test"],["--confirm-local-ai-configuration"]]{XCTAssertThrowsError(try CloudConfigurationImportRequest.parse(a))}
 }
 func testDescriptionDoesNotEchoPrivateFilenameOrData()throws{
  let r=try XCTUnwrap(CloudConfigurationImportRequest.parse(["--configure-ai-from-file","/tmp/private-secret.json","--confirm-local-ai-configuration"]))
  XCTAssertFalse(String(describing:r).contains("private-secret"))
 }
}
