import XCTest
@testable import KeeperCore

final class KeeperDeviceConfigurationTests:XCTestCase {
    let pin="11111111-2222-4333-8444-555555555555"
    func data(_ id:String="11111111-2222-4333-8444-555555555555")throws->Data{try JSONSerialization.data(withJSONObject:["schemaVersion":1,"deviceUUID":id])}
    func testNoConfigurationCannotRequestBluetoothOrConnect(){
        var engine=KeeperEngine()
        let effects=engine.handle(.start)
        XCTAssertFalse(effects.contains(.requestBluetooth));XCTAssertEqual(engine.phase,.failed)
        XCTAssertFalse(engine.isRunning)
        XCTAssertFalse(engine.handle(.bluetoothReady).contains(.scan))
        XCTAssertFalse(engine.handle(.candidate(id:pin,name:"小豹AI翻译棒录音版\u{04}",services:KeeperEngine.services)).contains(.connect))
    }
    func testConfigurationIsExplicitNormalizedAndRedacted()throws{
        let a=try KeeperDeviceConfiguration.importDocument(data(pin.lowercased()))
        XCTAssertEqual(a.targetID,pin)
        XCTAssertFalse(String(describing:a).contains(pin));XCTAssertFalse(String(reflecting:a).contains(pin))
    }
    func testRejectsInvalidOrUnrelatedDocuments()throws{
        for value in ["", "other", "00000000-0000-0000-0000-000000000000",pin+" "]{XCTAssertThrowsError(try KeeperDeviceConfiguration.importDocument(data(value)))}
        for object:[String:Any] in [["schemaVersion":true,"deviceUUID":pin],["schemaVersion":"1","deviceUUID":pin],["schemaVersion":2,"deviceUUID":pin],["schemaVersion":1,"deviceUUID":pin,"apiKey":"not-allowed"],["schemaVersion":1]]{
            XCTAssertThrowsError(try KeeperDeviceConfiguration.importDocument(JSONSerialization.data(withJSONObject:object)))
        }
        XCTAssertThrowsError(try KeeperDeviceConfiguration.importDocument(Data(repeating:65,count:16_385)))
    }
    func testInjectedPinDoesNotAuthorizeOtherDevices()throws{
        var engine=KeeperEngine(targetID:pin)
        XCTAssertTrue(engine.handle(.start).contains(.requestBluetooth));_ = engine.handle(.bluetoothReady)
        XCTAssertTrue(engine.handle(.candidate(id:"AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE",name:"小豹AI翻译棒录音版\u{04}",services:KeeperEngine.services)).isEmpty)
        XCTAssertTrue(engine.handle(.candidate(id:pin,name:"小豹AI翻译棒录音版\u{04}",services:KeeperEngine.services)).contains(.connect))
    }
    func testInvalidDirectPinsAlsoFailClosed(){
        for value in ["bad", "00000000-0000-0000-0000-000000000000"]{
            var engine=KeeperEngine(targetID:value);XCTAssertFalse(engine.handle(.start).contains(.requestBluetooth));XCTAssertEqual(engine.phase,.failed)
        }
    }
    func testPrivateResourceReaderRejectsLinksAndPublicModes()throws{
        let fm=FileManager.default,base=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DeviceProfileSynthetic-"+UUID().uuidString)
        try fm.createDirectory(at:base,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let file=base.appendingPathComponent("DeviceProfile.json")
        try data().write(to:file);try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        XCTAssertEqual(try KeeperDeviceConfiguration.loadPrivateFile(file).targetID,pin)
        try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:file.path)
        XCTAssertThrowsError(try KeeperDeviceConfiguration.loadPrivateFile(file))
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        let link=base.appendingPathComponent("link.json");try fm.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertThrowsError(try KeeperDeviceConfiguration.loadPrivateFile(link))
        let alias=base.appendingPathComponent("alias");try fm.createSymbolicLink(at:alias,withDestinationURL:base)
        XCTAssertThrowsError(try KeeperDeviceConfiguration.loadPrivateFile(alias.appendingPathComponent("DeviceProfile.json")))
        let hard=base.appendingPathComponent("hard.json");try fm.linkItem(at:file,to:hard)
        XCTAssertThrowsError(try KeeperDeviceConfiguration.loadPrivateFile(file))
    }
}
