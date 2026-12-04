import XCTest
import KeeperCore

final class SelfTestOutcomeTests: XCTestCase {
    func testDefaultHasNoSelfTestOrRestoreClaim() {
        let outcome = SelfTestOutcome()
        XCTAssertEqual(outcome.primary, .notRun)
        XCTAssertEqual(outcome.restore, .notNeeded)
        XCTAssertEqual(outcome.featureStatus, "未验证")
        XCTAssertEqual(outcome.message, "尚未运行自测")
        XCTAssertEqual(outcome, SelfTestOutcome())
    }

    func testOnlySuccessfulPrimaryAndConfirmedRestoreAreVerified() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        XCTAssertEqual(outcome.primary, .running)
        XCTAssertEqual(outcome.featureStatus, "验证中")
        outcome.completePrimarySuccessfully()
        XCTAssertEqual(outcome.primary, .passed)
        XCTAssertEqual(outcome.restore, .confirmed)
        XCTAssertEqual(outcome.featureStatus, "已验证")
        XCTAssertEqual(outcome.message, "自测全部通过，原值已恢复")
    }

    func testFallbackRestoreDoesNotTurnFailedPrimaryIntoPass() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        outcome.markPrimaryFailed()
        outcome.beginRestore()
        XCTAssertEqual(outcome.primary, .failed)
        XCTAssertEqual(outcome.restore, .pending)
        XCTAssertTrue(outcome.message.contains("自测未全部通过"))
        XCTAssertTrue(outcome.message.contains("恢复中"))
        outcome.completeRestore(success: true)
        XCTAssertEqual(outcome.primary, .failed)
        XCTAssertEqual(outcome.featureStatus, "已恢复")
        XCTAssertEqual(outcome.message, "自测未全部通过，但原值已恢复")
        outcome.completePrimarySuccessfully()
        XCTAssertEqual(outcome.primary, .failed, "A late success must not erase primary failure")
        XCTAssertEqual(outcome.featureStatus, "已恢复")
    }

    func testRestoreFailureKeepsBothFailureAndUnconfirmedWarning() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        outcome.markPrimaryFailed()
        outcome.beginRestore()
        outcome.completeRestore(success: false)
        XCTAssertEqual(outcome.primary, .failed)
        XCTAssertEqual(outcome.restore, .unconfirmed)
        XCTAssertEqual(outcome.featureStatus, "恢复未确认")
        XCTAssertTrue(outcome.message.contains("自测未全部通过"))
        XCTAssertTrue(outcome.message.contains("恢复未确认"))
        outcome.beginRestore()
        XCTAssertEqual(outcome.primary, .failed)
        outcome.completeRestore(success: true)
        XCTAssertEqual(outcome.featureStatus, "已恢复")
    }

    func testRestoreOldSnapshotDoesNotClaimNewSelfTestCompletion() {
        var outcome = SelfTestOutcome()
        outcome.beginRestore()
        XCTAssertEqual(outcome.primary, .notRun)
        XCTAssertEqual(outcome.restore, .pending)
        outcome.completeRestore(success: true)
        XCTAssertEqual(outcome.primary, .notRun)
        XCTAssertEqual(outcome.featureStatus, "已恢复")
        XCTAssertTrue(outcome.message.contains("未运行自测"))
        outcome.completePrimarySuccessfully()
        XCTAssertEqual(outcome.primary, .notRun)
        XCTAssertEqual(outcome.featureStatus, "已恢复")
    }

    func testRestoreCompletionChangesOnlyRestoreForEveryPrimaryState() {
        var running = SelfTestOutcome()
        running.begin()
        var passed = running
        passed.completePrimarySuccessfully()
        var failed = running
        failed.markPrimaryFailed()
        var cancelled = running
        cancelled.cancel(hasPendingRestore: false)
        for initial in [SelfTestOutcome(), running, passed, failed, cancelled] {
            var outcome = initial
            outcome.beginRestore()
            XCTAssertEqual(outcome.primary, initial.primary)
            XCTAssertEqual(outcome.restore, .pending)
            XCTAssertNotEqual(outcome.featureStatus, "已验证")
            outcome.completeRestore(success: false)
            XCTAssertEqual(outcome.primary, initial.primary)
            XCTAssertEqual(outcome.restore, .unconfirmed)
            XCTAssertNotEqual(outcome.featureStatus, "已验证")
            outcome.completeRestore(success: true)
            XCTAssertEqual(outcome.primary, initial.primary)
            XCTAssertEqual(outcome.restore, .confirmed)
            XCTAssertEqual(outcome.featureStatus, initial.primary == .passed ? "已验证" : "已恢复")
        }
    }

    func testCancellationWithPendingRestoreKeepsWarningAndNeverPasses() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        outcome.cancel(hasPendingRestore: true)
        XCTAssertEqual(outcome.primary, .cancelled)
        XCTAssertEqual(outcome.restore, .pending)
        XCTAssertEqual(outcome.featureStatus, "恢复中")
        XCTAssertTrue(outcome.message.contains("已取消"))
        XCTAssertTrue(outcome.message.contains("恢复中"))
        outcome.completeRestore(success: true)
        XCTAssertEqual(outcome.primary, .cancelled)
        XCTAssertEqual(outcome.featureStatus, "已恢复")
        outcome.completePrimarySuccessfully()
        XCTAssertEqual(outcome.primary, .cancelled)
    }

    func testCancellationWithoutRestoreDoesNotInventRecovery() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        outcome.cancel(hasPendingRestore: false)
        XCTAssertEqual(outcome.primary, .cancelled)
        XCTAssertEqual(outcome.restore, .notNeeded)
        XCTAssertEqual(outcome.featureStatus, "已取消")
        XCTAssertEqual(outcome.message, "自测已取消")
    }

    func testCancellationCannotDiscardKnownPendingOrUnconfirmedRestore() {
        for success in [false, true] {
            var outcome = SelfTestOutcome()
            outcome.begin()
            outcome.beginRestore()
            if success { outcome.completeRestore(success: false) }
            outcome.cancel(hasPendingRestore: false)
            XCTAssertEqual(outcome.restore, .unconfirmed)
            XCTAssertTrue(outcome.message.contains("恢复未确认"))
        }
    }

    func testCancellationPreservesFailureAndConfirmedRecovery() {
        var outcome = SelfTestOutcome()
        outcome.begin()
        outcome.markPrimaryFailed()
        outcome.completeRestore(success: true)
        outcome.cancel(hasPendingRestore: false)
        XCTAssertEqual(outcome.primary, .failed)
        XCTAssertEqual(outcome.restore, .confirmed)
        XCTAssertEqual(outcome.message, "自测未全部通过，但原值已恢复")
    }

    func testBeginStartsIndependentFreshRound() {
        var outcome = SelfTestOutcome()
        outcome.markPrimaryFailed()
        outcome.completeRestore(success: false)
        outcome.begin()
        XCTAssertEqual(outcome.primary, .running)
        XCTAssertEqual(outcome.restore, .notNeeded)
        XCTAssertEqual(outcome.message, "自测进行中")
    }

    func testRawValuesAndSendableValueSemantics() {
        func requireSendable<T: Sendable>(_ value: T) -> T { value }
        let original = requireSendable(SelfTestOutcome())
        var copy = original
        copy.begin()
        XCTAssertNotEqual(original, copy)
        XCTAssertEqual(SelfTestOutcome.Primary.failed.rawValue, "failed")
        XCTAssertEqual(SelfTestOutcome.Restore.unconfirmed.rawValue, "unconfirmed")
        XCTAssertEqual(requireSendable(SelfTestOutcome.Primary.running), .running)
        XCTAssertEqual(requireSendable(SelfTestOutcome.Restore.pending), .pending)
    }
}
