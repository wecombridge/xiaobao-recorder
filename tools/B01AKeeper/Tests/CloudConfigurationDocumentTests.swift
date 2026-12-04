import XCTest
import KeeperCore
import Darwin
final class CloudConfigurationDocumentTests:XCTestCase {
 private var valid:[String:String]{["dashscope_api_key":"sk-test-configuration-only","oss_access_key_id":"LTAITestOnly","oss_access_key_secret":"TestSecretNotReal123","oss_bucket":"private-test-bucket","oss_endpoint":"oss-cn-beijing.aliyuncs.com","oss_dir":"recordings"]}
 private func data(_ x:[String:String])->Data{try! JSONSerialization.data(withJSONObject:x)}
 func testReferenceShapeIsImportedWithoutCopyingSourceFile(){
  let f=try! CloudConfigurationFields.importDocument(data(valid))
  XCTAssertEqual(f.endpoint,"https://oss-cn-beijing.aliyuncs.com");XCTAssertEqual(f.bucket,"private-test-bucket")
  XCTAssertEqual(f.prefix,"recordings");XCTAssertEqual(f.apiKey,"sk-test-configuration-only")
  XCTAssertFalse(String(describing:f).contains("sk-test"));XCTAssertFalse(String(reflecting:f).contains("TestSecret"))
  XCTAssertEqual(Set(f.publicPreferences.keys),["endpoint","bucket","prefix","apiBase"])
 }
 func testOfficialWorkspaceEndpointIsPreservedAndRoundtrips()throws{
  var x=valid;x["api_base"]="https://llm-testworkspace.cn-beijing.maas.aliyuncs.com/"
  let f=try CloudConfigurationFields.importDocument(data(x))
  XCTAssertEqual(f.apiBase,"https://llm-testworkspace.cn-beijing.maas.aliyuncs.com")
  XCTAssertEqual(f.publicPreferences["apiBase"],f.apiBase)
  XCTAssertEqual(try CloudConfigurationFields.importDocument(f.keychainData()).apiBase,f.apiBase)
  for value in ["http://llm-test.cn-beijing.maas.aliyuncs.com","https://llm-test.cn-beijing.maas.aliyuncs.com.attacker.test","https://test@llm-test.cn-beijing.maas.aliyuncs.com","https://llm-test.cn-beijing.maas.aliyuncs.com/path","https://llm-test.cn-beijing.maas.aliyuncs.com?token=test"]{x["api_base"]=value;XCTAssertThrowsError(try CloudConfigurationFields.importDocument(data(x)))}
 }
 func testSecretKeychainRoundtripIsExplicitAndNotOrdinaryPreferences(){
  let f=try! CloudConfigurationFields.importDocument(data(valid))
  let r=try! CloudConfigurationFields.importDocument(f.keychainData())
  XCTAssertEqual(r.apiKey,f.apiKey);XCTAssertEqual(r.accessKeySecret,f.accessKeySecret)
  XCTAssertFalse(f.publicPreferences.values.contains(f.accessKeySecret))
 }
 func testRejectsMissingOversizedNonobjectAndMalformedDocuments(){
  for d in [Data(),Data("[]".utf8),Data("{bad".utf8),Data(repeating:65,count:16_385),data([:])]{XCTAssertThrowsError(try CloudConfigurationFields.importDocument(d))}
 }
 func testRefusesCredentialInjectionAndAlternateProviderDestinations(){
  for (key,value) in [("dashscope_api_key","sk-test\r\nAuthorization: leak"),("oss_access_key_id","LTAI:injected"),("oss_endpoint","http://oss-cn-beijing.aliyuncs.com"),("oss_endpoint","https://oss-cn-beijing.aliyuncs.com.attacker.test"),("oss_endpoint","https://test@oss-cn-beijing.aliyuncs.com"),("oss_endpoint","https://oss-cn-beijing.aliyuncs.com/path"),("oss_bucket","../bad"),("oss_dir","a/../b"),("oss_dir","a//b"),("api_base","https://attacker.test"),("asr_model","different-provider"),("llm_model","different-model")]{var x=valid;x[key]=value;XCTAssertThrowsError(try CloudConfigurationFields.importDocument(data(x)),key)}
 }
 func testPrivateImportUsesStrictNoFollowAncestryAndOwnedSingleLinkFile()throws{
  let p=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("CloudImportTests-"+UUID().uuidString)
  try FileManager.default.createDirectory(at:p,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
  let file=p.appendingPathComponent("config.json");try data(valid).write(to:file,options:.withoutOverwriting);XCTAssertEqual(chmod(file.path,0o600),0)
  XCTAssertEqual(try CloudConfigurationFields.importPrivateFile(file).bucket,"private-test-bucket")
  XCTAssertEqual(chmod(file.path,0o644),0);XCTAssertThrowsError(try CloudConfigurationFields.importPrivateFile(file));XCTAssertEqual(chmod(file.path,0o600),0)
  let link=p.appendingPathComponent("linked.json");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
  XCTAssertThrowsError(try CloudConfigurationFields.importPrivateFile(link))
  let parentLink=p.appendingPathComponent("parent");try FileManager.default.createSymbolicLink(at:parentLink,withDestinationURL:p)
  XCTAssertThrowsError(try CloudConfigurationFields.importPrivateFile(parentLink.appendingPathComponent("config.json")))
  let hard=p.appendingPathComponent("hard.json");XCTAssertEqual(Darwin.link(file.path,hard.path),0)
  XCTAssertThrowsError(try CloudConfigurationFields.importPrivateFile(file))
 }
 func testAllErrorsAreSafeAndDoNotReflectImportedValues(){
  var x=valid;x["oss_endpoint"]="https://secret-host.attacker.test?token=private"
  do{_=try CloudConfigurationFields.importDocument(data(x));XCTFail()}catch{XCTAssertFalse(error.localizedDescription.contains("private"));XCTAssertFalse(String(describing:error).contains("secret-host"))}
 }
}
