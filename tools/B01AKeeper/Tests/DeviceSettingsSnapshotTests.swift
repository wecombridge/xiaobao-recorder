import XCTest
import KeeperCore
final class DeviceSettingsSnapshotTests:XCTestCase {
    func testMissingSleepNeverProducesASleepWrite() {
        let s=DeviceSettingsSnapshot(volume:2,sleep:nil,lamp:true,name:"小豹")
        XCTAssertTrue(s.isValid)
        let commands=s.restorationPlan.map{$0.0}
        XCTAssertFalse(commands.contains{if case .setSleep = $0{return true};return false})
        XCTAssertEqual(commands,[.setName("小豹"),.readName,.setVolume(2),.readVolume,.setLamp(true),.readLamp])
    }
    func testAllKnownValuesHaveExactReadbackPlanAndCodableRoundtrip() throws {
        let s=DeviceSettingsSnapshot(volume:0,sleep:300,lamp:false,name:"原名称")
        XCTAssertTrue(s.isValid)
        let data=try JSONEncoder().encode(s),copy=try JSONDecoder().decode(DeviceSettingsSnapshot.self,from:data)
        XCTAssertEqual(copy,s)
        XCTAssertTrue(copy.restorationPlan.map{$0.0}.contains(.setSleep(300)))
    }
    func testInvalidOrEmptySnapshotsCannotWriteAnything() {
        let cases=[DeviceSettingsSnapshot(volume:nil,sleep:nil,lamp:nil,name:nil),.init(volume:5,sleep:nil,lamp:nil,name:nil),.init(volume:nil,sleep:0,lamp:nil,name:nil),.init(volume:nil,sleep:nil,lamp:nil,name:"")]
        for s in cases{XCTAssertFalse(s.isValid);XCTAssertTrue(s.restorationPlan.isEmpty)}
    }
}
