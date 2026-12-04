import XCTest
import KeeperCore

final class PartialACKTimingTests: XCTestCase {
    func testContinuousNewDataForTwoHoursNeverTriggersOrdinaryPartial() {
        var lastNewDataAt = 0.0
        let lastPartialAt = 0.0
        var ordinaryPartials = 0
        var incorrectPeriodicPartials = 0
        var periodicLastPartialAt = 0.0

        // Integer ticks avoid accumulating floating-point clock drift. No sleeps or I/O.
        for tick in 0...720_000 {
            let now = Double(tick) / 100.0
            lastNewDataAt = now // A first admission / verified progress every 10 ms.
            if PartialACKTiming.isDue(now: now, lastNewDataAt: lastNewDataAt,
                                      lastPartialAt: lastPartialAt) {
                ordinaryPartials += 1
            }
            // This deliberately wrong policy demonstrates the periodic-NACK regression.
            if now - periodicLastPartialAt >= 0.5 {
                incorrectPeriodicPartials += 1
                periodicLastPartialAt = now
            }
        }
        XCTAssertEqual(ordinaryPartials, 0)
        XCTAssertEqual(incorrectPeriodicPartials, 14_400)
    }

    func testSilenceThresholdIsInclusiveAtHalfASecond() {
        XCTAssertFalse(PartialACKTiming.isDue(now: 0.499999, lastNewDataAt: 0,
                                             lastPartialAt: 0))
        XCTAssertTrue(PartialACKTiming.isDue(now: 0.5, lastNewDataAt: 0,
                                            lastPartialAt: 0))
    }

    func testPartialCooldownRequiresAnotherHalfSecond() {
        XCTAssertTrue(PartialACKTiming.isDue(now: 1, lastNewDataAt: 0, lastPartialAt: 0.5))
        XCTAssertFalse(PartialACKTiming.isDue(now: 1.499999, lastNewDataAt: 0,
                                             lastPartialAt: 1))
        XCTAssertTrue(PartialACKTiming.isDue(now: 1.5, lastNewDataAt: 0, lastPartialAt: 1))
    }

    func testTrueHoleBecomesDueAfterDataStops() {
        // Model a hole followed by admitted data; the bitmap itself belongs to the receiver.
        let lastNewDataAt = 10.0
        XCTAssertFalse(PartialACKTiming.isDue(now: 10.499999, lastNewDataAt: lastNewDataAt,
                                             lastPartialAt: 8))
        XCTAssertTrue(PartialACKTiming.isDue(now: 10.5, lastNewDataAt: lastNewDataAt,
                                            lastPartialAt: 8))
    }

    func testDuplicateAndOutOfOrderNoiseCannotRenewProgress() {
        let lastNewDataAt = 4.0 // Caller must not advance this for unverified noise.
        for tick in 401...600 {
            let now = Double(tick) / 100.0
            XCTAssertEqual(PartialACKTiming.isDue(now: now, lastNewDataAt: lastNewDataAt,
                                                 lastPartialAt: 0), now >= 4.5)
        }
    }

    func testVerifiedProgressRestartsSilenceWindow() {
        XCTAssertTrue(PartialACKTiming.isDue(now: 5, lastNewDataAt: 4, lastPartialAt: 0))
        XCTAssertFalse(PartialACKTiming.isDue(now: 5, lastNewDataAt: 5, lastPartialAt: 0))
        XCTAssertTrue(PartialACKTiming.isDue(now: 5.5, lastNewDataAt: 5, lastPartialAt: 0))
    }

    func testInvalidClockInAnyPositionIsRejected() {
        for invalid in [Double.nan, Double.infinity, -Double.infinity, -1.0] {
            XCTAssertFalse(PartialACKTiming.isDue(now: invalid, lastNewDataAt: 0,
                                                 lastPartialAt: 0))
            XCTAssertFalse(PartialACKTiming.isDue(now: 2, lastNewDataAt: invalid,
                                                 lastPartialAt: 0))
            XCTAssertFalse(PartialACKTiming.isDue(now: 2, lastNewDataAt: 0,
                                                 lastPartialAt: invalid))
        }
    }

    func testReversedClocksAndEqualTimestampsAreNotDue() {
        XCTAssertFalse(PartialACKTiming.isDue(now: 1, lastNewDataAt: 2, lastPartialAt: 0))
        XCTAssertFalse(PartialACKTiming.isDue(now: 1, lastNewDataAt: 0, lastPartialAt: 2))
        XCTAssertFalse(PartialACKTiming.isDue(now: 0, lastNewDataAt: 0, lastPartialAt: 0))
        XCTAssertFalse(PartialACKTiming.isDue(now: 1, lastNewDataAt: 1, lastPartialAt: 0))
        XCTAssertFalse(PartialACKTiming.isDue(now: 1, lastNewDataAt: 0, lastPartialAt: 1))
    }
}
