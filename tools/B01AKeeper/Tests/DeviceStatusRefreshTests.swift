import XCTest
@testable import KeeperCore

final class DeviceStatusRefreshTests:XCTestCase {
    func testImmediateBatteryThenInitialAndPeriodicRefresh() {
        var plan=DeviceStatusRefresh()
        XCTAssertEqual(plan.next(now:0,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:0,canPoll:true,batteryAvailable:true),.initialStatus)
        XCTAssertNil(plan.next(now:29.9,canPoll:true,batteryAvailable:true))
        XCTAssertEqual(plan.next(now:30,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:60,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:60,canPoll:true,batteryAvailable:true),.dynamicStatus)
        XCTAssertNil(plan.next(now:60,canPoll:true,batteryAvailable:true))
    }
    func testBusyDoesNotConsumeInitialOrQueueMissedIntervals() {
        var plan=DeviceStatusRefresh()
        XCTAssertNil(plan.next(now:100,canPoll:false,batteryAvailable:true))
        XCTAssertEqual(plan.next(now:200,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:200,canPoll:true,batteryAvailable:true),.initialStatus)
        XCTAssertNil(plan.next(now:1000,canPoll:false,batteryAvailable:true))
        XCTAssertEqual(plan.next(now:1000,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:1000,canPoll:true,batteryAvailable:true),.dynamicStatus)
        XCTAssertNil(plan.next(now:1000,canPoll:true,batteryAvailable:true))
    }
    func testMissingAndLateBatteryCharacteristic() {
        var plan=DeviceStatusRefresh()
        XCTAssertEqual(plan.next(now:0,canPoll:true,batteryAvailable:false),.initialStatus)
        XCTAssertNil(plan.next(now:10,canPoll:true,batteryAvailable:false))
        XCTAssertEqual(plan.next(now:11,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:60,canPoll:true,batteryAvailable:false),.dynamicStatus)
    }
    func testReconnectAndInvalidClock() {
        var plan=DeviceStatusRefresh()
        for now in [Double.nan,Double.infinity,-Double.infinity] {XCTAssertNil(plan.next(now:now,canPoll:true,batteryAvailable:true))}
        XCTAssertEqual(plan.next(now:100,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:100,canPoll:true,batteryAvailable:true),.initialStatus)
        XCTAssertNil(plan.next(now:1,canPoll:true,batteryAvailable:true))
        XCTAssertEqual(plan.next(now:31,canPoll:true,batteryAvailable:true),.battery)
        plan.reset()
        XCTAssertEqual(plan.next(now:32,canPoll:true,batteryAvailable:true),.battery)
        XCTAssertEqual(plan.next(now:32,canPoll:true,batteryAvailable:true),.initialStatus)
    }
}
