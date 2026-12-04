import XCTest
import Foundation
@testable import KeeperCore
import CryptoKit
import Darwin
private final class MockCloudURLProtocol:URLProtocol,@unchecked Sendable {
 final class Scenario:@unchecked Sendable {let lock=NSLock();var status=200;var chunks=[Data("ok".utf8)];var declared:Int?;var seen=0}
 static let scenario=Scenario()
 override class func canInit(with request:URLRequest)->Bool{true}
 override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
 override func startLoading(){
  let x=Self.scenario;x.lock.lock();x.seen+=1;let status=x.status,chunks=x.chunks,declared=x.declared;x.lock.unlock()
  var headers=["Content-Type":"application/json"];if let declared{headers["Content-Length"]=String(declared)}
  client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!,cacheStoragePolicy:.notAllowed)
  for d in chunks{client?.urlProtocol(self,didLoad:d)}
  client?.urlProtocolDidFinishLoading(self)
 }
 override func stopLoading(){}
}
final class RecorderHTTPTransportTests:XCTestCase {
 private func transport()->RecorderHTTPTransport{
  RecorderHTTPTransport(configurationFactory:{let c=URLSessionConfiguration.ephemeral;c.protocolClasses=[MockCloudURLProtocol.self];return c})
 }
 override func setUp(){let x=MockCloudURLProtocol.scenario;x.lock.lock();x.status=200;x.chunks=[Data("ok".utf8)];x.declared=nil;x.seen=0;x.lock.unlock()}
 func testOnlyExplicitTrustedHTTPSRequestsAreAccepted()async throws{
  for address in ["http://dashscope.aliyuncs.com/a","https://attacker.test/a","https://test@dashscope.aliyuncs.com/a","https://dashscope.aliyuncs.com:8443/a"]{
   do{_=try await transport().send(.init(method:"GET",url:URL(string:address)!,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.invalidInput)}
  }
  XCTAssertEqual(MockCloudURLProtocol.scenario.seen,0)
 }
 func testCredentialIsolationAndStreamingResponseBounds()async throws{
  do{_=try await transport().send(.init(method:"GET",url:URL(string:"https://bucket.oss-cn-beijing.aliyuncs.com/a")!,headers:["Authorization":"Bearer fake-secret"],maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.invalidInput)}
  let x=MockCloudURLProtocol.scenario;x.lock.withLock{x.chunks=[Data(repeating:65,count:40),Data(repeating:66,count:40)]}
  do{_=try await transport().send(.init(method:"GET",url:URL(string:"https://dashscope.aliyuncs.com/a")!,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.oversizedResponse)}
 }
 func testOfficialWorkspaceBearerUsesOnlyRecognizedAPIHost()async throws{
  let r=try await transport().send(.init(method:"GET",url:URL(string:"https://llm-testworkspace.cn-beijing.maas.aliyuncs.com/api/v1/tasks/fake")!,headers:["Authorization":"Bearer fake-test-key"],maxResponseBytes:64))
  XCTAssertEqual(r.status,200)
  for host in ["llm-testworkspace.cn-beijing.maas.aliyuncs.com.attacker.test","other.cn-beijing.maas.aliyuncs.com","bucket.oss-cn-beijing.aliyuncs.com"]{
   do{_=try await transport().send(.init(method:"GET",url:URL(string:"https://"+host+"/a")!,headers:["Authorization":"Bearer fake-test-key"],maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.invalidInput)}
  }
 }
 func testDeclaredOversizeAndRedirectAreNeverFollowed()async throws{
  let x=MockCloudURLProtocol.scenario;x.lock.withLock{x.declared=100}
  do{_=try await transport().send(.init(method:"GET",url:URL(string:"https://dashscope.aliyuncs.com/a")!,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.oversizedResponse)}
  x.lock.withLock{x.declared=nil;x.status=302}
  do{_=try await transport().send(.init(method:"GET",url:URL(string:"https://dashscope.aliyuncs.com/a")!,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.protocolViolation)}
 }
 private func syntheticFile()throws->(URL,Data){
  let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("HTTPUploadTests-"+UUID().uuidString)
  try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
  let file=root.appendingPathComponent("audio.wav"),data=Data((0..<65536).map{UInt8($0%251)})
  try data.write(to:file,options:.withoutOverwriting);XCTAssertEqual(chmod(file.path,0o600),0);return(file,data)
 }
 func testUploadHashMismatchIsRejectedBeforeAnyNetwork()async throws{
  let (file,_)=try syntheticFile()
  do{_=try await transport().send(.init(method:"PUT",url:URL(string:"https://bucket.oss-cn-beijing.aliyuncs.com/a")!,headers:["x-oss-meta-sha256":String(repeating:"0",count:64)],uploadFile:file,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.invalidInput)}
  XCTAssertEqual(MockCloudURLProtocol.scenario.seen,0)
 }
 func testPinnedInputStreamKeepsAuthorizedBytesEvenIfPathIsReplacedAfterOpeningStream()throws{
  let (file,data)=try syntheticFile();let upload=try RecorderHTTPUpload(url:file)
  try upload.authorize(sha256:SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined())
  let stream=try upload.stream()
  try FileManager.default.moveItem(at:file,to:file.deletingLastPathComponent().appendingPathComponent("original.wav"))
  try Data(repeating:99,count:data.count).write(to:file,options:.withoutOverwriting)
  stream.open();defer{stream.close()};var actual=Data(),buffer=[UInt8](repeating:0,count:4096)
  while true{let n=stream.read(&buffer,maxLength:buffer.count);XCTAssertGreaterThanOrEqual(n,0);if n<=0{break};actual.append(contentsOf:buffer.prefix(n))}
  XCTAssertEqual(actual,data);XCTAssertThrowsError(try upload.verify())
 }
 func testHEADAllowsObjectLengthLargerThanResponseBodyBudget()async throws{
  let x=MockCloudURLProtocol.scenario;x.lock.withLock{x.declared=194_737_324;x.chunks=[]}
  let r=try await transport().send(.init(method:"HEAD",url:URL(string:"https://bucket.oss-cn-beijing.aliyuncs.com/a")!,maxResponseBytes:64))
  XCTAssertEqual(r.status,200);XCTAssertTrue(r.body.isEmpty)
 }
 func testValidResponseAndCancellationAreTypedWithoutRemoteText()async throws{
  let r=try await transport().send(.init(method:"GET",url:URL(string:"https://dashscope.aliyuncs.com/a")!,maxResponseBytes:64))
  XCTAssertEqual(r.status,200);XCTAssertEqual(r.body,Data("ok".utf8))
  do{_=try await transport().send(.init(method:"TRACE",url:URL(string:"https://dashscope.aliyuncs.com/a")!,maxResponseBytes:64));XCTFail()}catch{XCTAssertEqual(error as? RecorderCloudError,.invalidInput)}
 }
}
