#if AUDIO_RECEIVER_STANDALONE
class XCTestCase {}
private func XCTAssertEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
                                           file: StaticString = #file, line: UInt = #line) {
    do { let equal = try lhs() == rhs(); precondition(equal, "Values differ", file: file, line: line) }
    catch { fatalError("Unexpected error: \(error)", file: file, line: line) }
}
private func XCTAssertNil<T>(_ value: T?) { precondition(value == nil) }
private func XCTAssertNotNil<T>(_ value: T?) { precondition(value != nil) }
private func XCTAssertThrowsError<T>(_ value: @autoclosure () throws -> T) {
    do { _ = try value() } catch { return }
    fatalError("Expected an error")
}
#else
import XCTest
@testable import KeeperCore
#endif

final class AudioReceiverTests: XCTestCase {
    private func packets(_ bytes: [UInt8], size: Int, start: Int = 0) -> [[UInt8]] {
        var result: [[UInt8]] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + size - 1, bytes.count)
            result.append([UInt8((start + result.count) % 256)] + bytes[offset..<end])
            offset = end
        }
        return result
    }
    private let group = (0..<360).map { UInt8($0 % 251) }

    func testRequiresBeginAndResets() throws {
        var r = AudioReceiver()
        XCTAssertNotNil(r.ingest([0, 1]).failure)
        r.begin()
        for p in packets(group, size: 40) { XCTAssertNil(r.ingest(p).failure) }
        XCTAssertEqual(r.totalBytes, 360)
        r.begin()
        XCTAssertEqual(r.totalBytes, 0)
        XCTAssertEqual(try r.finish(expectedBytes: 0), [])
        XCTAssertThrowsError(try r.finish())
    }
    func testAllModesAndBitmap() throws {
        for (size, bitmap) in [(20, [UInt8(255),255,224]), (40, [255,192,0]), (80, [248,0,0])] {
            var r = AudioReceiver(packetSize: size)
            r.begin()
            var last: AudioReceiveResult?
            for p in packets(group, size: size) { last = r.ingest(p) }
            XCTAssertEqual(last?.ack, [8,0] + bitmap)
            XCTAssertEqual(try r.finish(expectedBytes: 360), group)
        }
    }
    func testReorderDuplicateAndMissingBitmap() throws {
        var r = AudioReceiver(); r.begin()
        let p = packets(group, size: 40)
        XCTAssertEqual(r.ingest(p[1]).ack, [8,0,64,0,0])
        XCTAssertEqual(r.ingest(p[1]).acceptedBytes, 0)
        for i in 2..<p.count { _ = r.ingest(p[i]) }
        XCTAssertThrowsError(try r.finish(expectedBytes: 360))
        XCTAssertEqual(r.ingest(p[0]).acceptedBytes, 39)
        XCTAssertEqual(try r.finish(expectedBytes: 360), group)
    }
    func testWrapAndMultipleBufferedGroups() throws {
        var r = AudioReceiver(); r.begin()
        var expected: [UInt8] = []
        for n in 0..<27 {
            for p in packets(group, size: 40, start: n * 10) { XCTAssertNil(r.ingest(p).failure) }
            expected += group
        }
        XCTAssertEqual(try r.finish(expectedBytes: expected.count), expected)
        r.begin()
        let p = packets(group, size: 40)
        for packet in packets(group, size: 40, start: 10) { _ = r.ingest(packet) }
        for packet in p.dropLast() { _ = r.ingest(packet) }
        let result = r.ingest(p.last!)
        XCTAssertEqual(result.acknowledgements, [[8,0,255,192,0],[8,10,255,192,0]])
        XCTAssertEqual(try r.finish(expectedBytes: 720), group + group)
    }
    func testDrainedGroupsRetainBufferedTailBitmap() throws {
        for precedingGroups in [0, 25] {
            for drainedGroups in [1, 2] {
                var r = AudioReceiver(packetSize: 40); r.begin()
                for n in 0..<precedingGroups {
                    for packet in packets(group, size: 40, start: n * 10) {
                        XCTAssertNil(r.ingest(packet).failure)
                    }
                }
                let start = precedingGroups * 10
                let tail = Array(group.prefix(117))
                for packet in packets(tail, size: 40, start: start + drainedGroups * 10) {
                    XCTAssertNil(r.ingest(packet).failure)
                }
                if drainedGroups == 2 {
                    for packet in packets(group, size: 40, start: start + 10) {
                        XCTAssertNil(r.ingest(packet).failure)
                    }
                }
                let oldGroup = packets(group, size: 40, start: start)
                for packet in oldGroup.dropLast() { XCTAssertNil(r.ingest(packet).failure) }

                let result = r.ingest(oldGroup.last!)
                let tailACK: [UInt8] = [8, UInt8((start + drainedGroups * 10) % 256), 224, 0, 0]
                let fullACKs: [[UInt8]] = (0..<drainedGroups).map {
                    [8, UInt8((start + $0 * 10) % 256), 255, 192, 0]
                }
                XCTAssertEqual(result.acknowledgements, fullACKs + [tailACK])
                XCTAssertEqual(result.ack, tailACK)
                XCTAssertEqual(result.acceptedBytes, 9)
                let expected = Array(repeating: group, count: precedingGroups + drainedGroups).flatMap { $0 } + tail
                XCTAssertEqual(r.totalBytes, expected.count)
                XCTAssertEqual(try r.finish(expectedBytes: expected.count), expected)
            }
        }
    }
    func testTailNeedsExactLengthAndNoGaps() throws {
        var r = AudioReceiver(); r.begin()
        let tail = Array(group.prefix(80))
        for p in packets(tail, size: 40) { _ = r.ingest(p) }
        XCTAssertThrowsError(try r.finish())
        XCTAssertThrowsError(try r.finish(expectedBytes: 79))
        XCTAssertEqual(try r.finish(expectedBytes: 80), tail)
        r.begin()
        let nearFull = Array(group.prefix(359))
        for p in packets(nearFull, size: 40) { XCTAssertNil(r.ingest(p).failure) }
        XCTAssertEqual(try r.finish(expectedBytes: 359), nearFull)
        r.begin()
        for p in packets(nearFull, size: 40) { _ = r.ingest(p) }
        for p in packets(group, size: 40, start: 10) { _ = r.ingest(p) }
        XCTAssertThrowsError(try r.finish(expectedBytes: 719))
        r.begin()
        _ = r.ingest([1, 7])
        XCTAssertThrowsError(try r.finish(expectedBytes: 1))
    }
    func testMalformedConflictLimitAndConfiguration() throws {
        for size in [0,1,19,41,Int.max] {
            var r = AudioReceiver(packetSize: size); r.begin()
            XCTAssertNotNil(r.ingest([0,1]).failure)
            XCTAssertThrowsError(try r.finish())
        }
        for bad in [[], [UInt8(0)], [UInt8](repeating: 0, count: 41)] {
            var r = AudioReceiver(); r.begin()
            XCTAssertNotNil(r.ingest(bad).failure)
            XCTAssertThrowsError(try r.finish())
        }
        var r = AudioReceiver(maxBytes: 38); r.begin()
        XCTAssertNotNil(r.ingest([0] + [UInt8](repeating: 1, count: 39)).failure)
        XCTAssertEqual(r.totalBytes, 0)
        r = AudioReceiver(); r.begin()
        _ = r.ingest([0,1])
        XCTAssertNotNil(r.ingest([0,2]).failure)
        XCTAssertThrowsError(try r.finish(expectedBytes: 1))
        r.begin()
        XCTAssertEqual(r.ingest([100,1]).acceptedBytes, 0)
        XCTAssertEqual(r.totalBytes, 0)
        XCTAssertThrowsError(try r.finish(expectedBytes: -1))
    }
    func testRecoveryRequiresTwoActualNACKEpochsAndResets() throws {
        for size in [20,40,80] {
            var r = AudioReceiver(packetSize: size, duplicateRecovery: .nackConfirmedRetransmission)
            r.begin()
            let old = packets(group, size: size)
            let freshBytes = group.map { $0 ^ 127 }
            let fresh = packets(freshBytes, size: size)
            // Every old non-conflicting slot is untrusted too, not mixed with fresh slot 0.
            for p in old.dropLast() { _ = r.ingest(p) }
            let conflict = r.ingest(fresh[0])
            XCTAssertNil(conflict.failure)
            XCTAssertEqual(conflict.acceptedBytes, 0)
            XCTAssertEqual(conflict.verifiedBytes, [])
            XCTAssertEqual(conflict.ack, [8,0,0,0,0])
            XCTAssertEqual(r.pendingConflictCount, 1)
            XCTAssertEqual(r.acknowledgementForSubmission([8,0,128,0,0]), [8,0,0,0,0])
            XCTAssertEqual(r.acknowledgementForSubmission([8,246,128,0,0]), [8,246,128,0,0])
            // No data before a real whole-group NACK is eligible as candidate data.
            // This distinct burst must not poison or seed the actual fresh candidate.
            let premature = packets(group.map { $0 ^ 63 }, size: size)
            for p in premature { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            XCTAssertThrowsError(try r.finish(expectedBytes: 360))
            XCTAssertEqual(r.recoveryACKNeeded, true)
            // Partial bitmap 0 for slot 0, malformed, wrong-group, illegal unused bits.
            for ack: [UInt8] in [[8,0,0], [9,0,0,0,0], [8,10,0,0,0],
                                  [8,0,0,0,1], [8,0,64,0,0]] {
                r.acknowledgementSubmitted(ack)
                for p in fresh { XCTAssertNil(r.ingest(p).failure) }
                XCTAssertEqual(r.recoveryACKNeeded, true)
            }
            // Multiple pre-submitted NACKs are one round, not two.
            for _ in 0..<3 { r.acknowledgementSubmitted([8,0,0,0,0]) }
            XCTAssertEqual(r.recoveryACKNeeded, false)
            for p in fresh.dropLast().reversed() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            r.acknowledgementSubmitted([8,0,0,0,0]) // Too early: round 1 incomplete.
            for _ in 0..<3 { XCTAssertEqual(r.ingest(fresh[0]).verifiedBytes, []) }
            XCTAssertEqual(r.recoveryACKNeeded, false)
            XCTAssertEqual(r.ingest(fresh.last!).verifiedBytes, [])
            XCTAssertEqual(r.recoveryACKNeeded, true)
            // Even a full additional burst in the same epoch cannot confirm.
            for p in fresh { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            XCTAssertEqual(r.pendingConflictCount, 1)
            r.acknowledgementSubmitted([8,0,0,0,0])
            XCTAssertEqual(r.recoveryACKNeeded, false)
            for p in fresh.dropFirst().reversed() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            for _ in 0..<3 { XCTAssertEqual(r.ingest(fresh.last!).verifiedBytes, []) }
            XCTAssertEqual(r.pendingConflictCount, 1)
            let resolved = r.ingest(fresh[0])
            XCTAssertEqual(resolved.verifiedBytes, freshBytes)
            XCTAssertEqual(resolved.acceptedBytes, 0)
            XCTAssertEqual(r.pendingConflictCount, 0)
            XCTAssertEqual(r.recoveredConflictCount, 1)
            XCTAssertEqual(r.totalBytes, 360)
            XCTAssertEqual(r.acceptedNotificationCount, fresh.count)
            XCTAssertEqual(try r.finish(expectedBytes: 360), freshBytes)
            r.begin()
            XCTAssertEqual(r.pendingConflictCount, 0)
            XCTAssertEqual(r.recoveredConflictCount, 0)
            r.acknowledgementSubmitted([8,0,0,0,0]) // Pre-conflict submissions grant nothing.
            _ = r.ingest(old[0]); _ = r.ingest(fresh[0])
            for p in fresh { _ = r.ingest(p) }
            XCTAssertEqual(r.recoveryACKNeeded, true)
        }
    }

    func testRecoveryRejectsLengthChangesAndBoundedCandidateChurn() throws {
        let old = packets(group, size: 40)
        let fresh = packets(group.map { $0 ^ 127 }, size: 40)
        for secondEpoch in [false, true] {
            for changedLength in [false, true] {
                var r = AudioReceiver(duplicateRecovery: .nackConfirmedRetransmission)
                r.begin()
                _ = r.ingest(old[0]); _ = r.ingest(fresh[0])
                r.acknowledgementSubmitted([8,0,0,0,0])
                for p in fresh { XCTAssertNil(r.ingest(p).failure) }
                if secondEpoch { r.acknowledgementSubmitted([8,0,0,0,0]) }
                // A previously NON-conflicting slot must agree, not only conflicted slot 0.
                var bad = fresh[1]
                if changedLength { bad.removeLast() } else { bad[1] ^= 1 }
                XCTAssertEqual(r.ingest(bad).failure, "conflictingDuplicate")
                XCTAssertEqual(r.ingest(fresh[1]).failure, "conflictingDuplicate")
                XCTAssertEqual(r.emittedBytes, 0)
                XCTAssertThrowsError(try r.finish(expectedBytes: 360))
            }
        }
        var r = AudioReceiver(duplicateRecovery: .nackConfirmedRetransmission)
        r.begin()
        _ = r.ingest(old[0])
        XCTAssertEqual(r.ingest(Array(fresh[0].dropLast())).failure, "conflictingDuplicate")
        // A previously reserved partial canonical payload cannot be expanded or forged.
        r.begin()
        _ = r.ingest([0,1]); _ = r.ingest([0,2])
        r.acknowledgementSubmitted([8,0,0,0,0])
        XCTAssertEqual(r.ingest(old[0]).failure, "conflictingDuplicate")
        // Invalid first arrival in a fresh round is rejected, not counted as a reservation.
        r.begin()
        _ = r.ingest(old[0]); _ = r.ingest(fresh[0])
        r.acknowledgementSubmitted([8,0,0,0,0])
        XCTAssertEqual(r.ingest([1,7]).failure, "conflictingDuplicate")
        XCTAssertEqual(r.totalBytes, 39)
        XCTAssertEqual(r.acceptedNotificationCount, 1)
        XCTAssertEqual(r.pendingPacketCount, 1)
    }

    func testPreSubmittedNACKsDoNotCountAsSecondFreshEpoch() throws {
        var r = AudioReceiver(duplicateRecovery: .nackConfirmedRetransmission)
        r.begin()
        let ps = packets(group, size: 40)
        _ = r.ingest(ps[0])
        var bad = ps[0]; bad[1] ^= 1
        _ = r.ingest(bad)
        for _ in 0..<3 { r.acknowledgementSubmitted([8,0,0,0,0]) }
        // Two fresh copies of just one slot never recover a group.
        for _ in 0..<3 { XCTAssertNil(r.ingest(ps[0]).failure) }
        r.acknowledgementSubmitted([8,0,0,0,0])
        for _ in 0..<3 { XCTAssertEqual(r.ingest(ps[0]).verifiedBytes, []) }
        XCTAssertEqual(r.pendingConflictCount, 1)
        XCTAssertEqual(r.totalBytes, 39)
        XCTAssertEqual(r.acceptedNotificationCount, 1)
        XCTAssertThrowsError(try r.finish(expectedBytes: 39))
        // Terminal short groups cannot be synthesized into a 360B recovery candidate.
        r.begin()
        _ = r.ingest([0,1]); _ = r.ingest([0,2])
        XCTAssertThrowsError(try r.finish(expectedBytes: 1))
        r.begin()
        XCTAssertEqual(r.recoveryACKNeeded, false)
    }

    func testRecoveryACKNeededTracksOnlyCurrentSubmissionStages() throws {
        var r = AudioReceiver(duplicateRecovery: .nackConfirmedRetransmission)
        XCTAssertEqual(r.recoveryACKNeeded, false)
        r.begin()
        let ps = packets(group, size: 40)
        _ = r.ingest(ps[0]); var bad = ps[0]; bad[1] ^= 1; _ = r.ingest(bad)
        XCTAssertEqual(r.recoveryACKNeeded, true)
        r.acknowledgementSubmitted([8,0,64,0,0])
        XCTAssertEqual(r.recoveryACKNeeded, true)
        r.acknowledgementSubmitted([8,0,0,0,0])
        for p in ps.dropLast() { _ = r.ingest(p) }
        XCTAssertEqual(r.recoveryACKNeeded, false)
        _ = r.ingest(ps.last!)
        XCTAssertEqual(r.recoveryACKNeeded, true)
        r.acknowledgementSubmitted([8,0,0,0,0])
        XCTAssertEqual(r.recoveryACKNeeded, false)
        for p in ps { _ = r.ingest(p) }
        XCTAssertEqual(try r.finish(expectedBytes: 360), group)
        r.begin()
        _ = r.ingest(ps[0]); _ = r.ingest(bad)
        _ = r.ingest([])
        XCTAssertEqual(r.recoveryACKNeeded, false)
    }

    func testFullGroupPaddingAndShortMiddleRejected() throws {
        var r = AudioReceiver(); r.begin()
        var p = packets(group, size: 40)
        p[p.count - 1] += [UInt8](repeating: 222, count: 30)
        for packet in p { XCTAssertNil(r.ingest(packet).failure) }
        XCTAssertEqual(r.totalBytes, 360)
        XCTAssertEqual(try r.finish(), group)
        r.begin()
        _ = r.ingest([0,1])
        XCTAssertNotNil(r.ingest([1,2]).failure)
        XCTAssertThrowsError(try r.finish(expectedBytes: 2))
    }
}

#if AUDIO_RECEIVER_STANDALONE
@main
struct AudioReceiverTestMain {
    static func main() {
        let cases: [(String, (AudioReceiverTests) -> () throws -> Void)] = [
            ("testRequiresBeginAndResets", AudioReceiverTests.testRequiresBeginAndResets),
            ("testAllModesAndBitmap", AudioReceiverTests.testAllModesAndBitmap),
            ("testReorderDuplicateAndMissingBitmap", AudioReceiverTests.testReorderDuplicateAndMissingBitmap),
            ("testWrapAndMultipleBufferedGroups", AudioReceiverTests.testWrapAndMultipleBufferedGroups),
            ("testDrainedGroupsRetainBufferedTailBitmap", AudioReceiverTests.testDrainedGroupsRetainBufferedTailBitmap),
            ("testTailNeedsExactLengthAndNoGaps", AudioReceiverTests.testTailNeedsExactLengthAndNoGaps),
            ("testMalformedConflictLimitAndConfiguration", AudioReceiverTests.testMalformedConflictLimitAndConfiguration),
            ("testRecoveryRequiresTwoActualNACKEpochsAndResets", AudioReceiverTests.testRecoveryRequiresTwoActualNACKEpochsAndResets),
            ("testRecoveryRejectsLengthChangesAndBoundedCandidateChurn", AudioReceiverTests.testRecoveryRejectsLengthChangesAndBoundedCandidateChurn),
            ("testPreSubmittedNACKsDoNotCountAsSecondFreshEpoch", AudioReceiverTests.testPreSubmittedNACKsDoNotCountAsSecondFreshEpoch),
            ("testRecoveryACKNeededTracksOnlyCurrentSubmissionStages", AudioReceiverTests.testRecoveryACKNeededTracksOnlyCurrentSubmissionStages),
            ("testFullGroupPaddingAndShortMiddleRejected", AudioReceiverTests.testFullGroupPaddingAndShortMiddleRejected)
        ]
        for (name, method) in cases {
            do { try method(AudioReceiverTests())(); print("PASS \(name)") }
            catch { fatalError("FAIL \(name): \(error)") }
        }
        print("\(cases.count) offline tests passed")
    }
}
#endif
