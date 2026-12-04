#if AUDIO_STREAMING_STANDALONE
class XCTestCase {}
private func XCTAssertEqual<T: Equatable>(_ lhs: @autoclosure () throws -> T, _ rhs: @autoclosure () throws -> T,
                                           file: StaticString = #file, line: UInt = #line) {
    do { let equal = try lhs() == rhs(); precondition(equal, "Values differ", file: file, line: line) }
    catch { fatalError("Unexpected error: \(error)", file: file, line: line) }
}
private func XCTAssertNil<T>(_ value: T?) { precondition(value == nil) }
private func XCTAssertLessThanOrEqual(_ lhs: Int, _ rhs: Int) { precondition(lhs <= rhs) }
private func XCTAssertThrowsError<T>(_ value: @autoclosure () throws -> T) {
    do { _ = try value() } catch { return }
    fatalError("Expected an error")
}
#else
import XCTest
@testable import KeeperCore
#endif

final class AudioStreamingTests: XCTestCase {
    private func group(_ number: Int) -> [UInt8] {
        (0..<360).map { UInt8(($0 + number) % 251) }
    }

    private func packets(_ bytes: [UInt8], size: Int = 40, start: Int = 0) -> [[UInt8]] {
        stride(from: 0, to: bytes.count, by: size - 1).enumerated().map { slot, offset in
            [UInt8((start + slot) % 256)] + bytes[offset..<min(offset + size - 1, bytes.count)]
        }
    }

    func testTwoHourSyntheticStreamsStayBoundedAcrossWraps() throws {
        // Siren: 40 compressed bytes / 320 samples at 16 kHz = 2,000 bytes/second.
        // Two hours of equivalent compressed byte volume, accelerated without timers/I/O.
        // Each mode crosses 256-sequence wraps hundreds of times; no audio is decoded.
        let groups = 2 * 60 * 60 * 2000 / 360
        for size in [20, 40, 80] {
            var r = AudioReceiver(packetSize: size, maxBytes: Int(UInt32.max), streaming: true)
            r.begin()
            let slots = (360 + size - 2) / (size - 1)
            var delivered = 0
            for n in 0..<groups {
                let expected = group(n)
                let ps = packets(expected, size: size, start: n * slots)
                for (slot, p) in ps.enumerated() {
                    let result = r.ingest(p)
                    XCTAssertNil(result.failure)
                    XCTAssertEqual(result.verifiedBytes, slot == ps.count - 1 ? expected : [])
                    delivered += result.verifiedBytes.count
                    let accepted = n * slots + slot + 1
                    XCTAssertEqual(r.acceptedNotificationCount, accepted)
                    XCTAssertEqual(r.observedNotificationCount, accepted * 2 - 1)
                    XCTAssertEqual(r.expectedSequence, ((n + (slot == slots - 1 ? 1 : 0)) * slots) % 256)
                    XCTAssertEqual(r.pendingPacketCount, slot == slots - 1 ? 0 : slot + 1)
                    XCTAssertEqual(result.acceptedBytes, min(360 - slot * (size - 1), size - 1))
                    XCTAssertEqual(r.totalBytes, n * 360 + min((slot + 1) * (size - 1), 360))
                    XCTAssertLessThanOrEqual(r.retainedByteCount, 1080)
                    let duplicate = r.ingest(p)
                    XCTAssertNil(duplicate.failure)
                    XCTAssertEqual(duplicate.verifiedBytes, [])
                    XCTAssertEqual(duplicate.acceptedBytes, 0)
                    XCTAssertEqual(r.acceptedNotificationCount, accepted)
                    XCTAssertEqual(r.observedNotificationCount, accepted * 2)
                    XCTAssertLessThanOrEqual(r.retainedByteCount, 1080)
                }
                XCTAssertEqual(r.retainedByteCount, 0)
            }
            XCTAssertEqual(delivered, groups * 360)
            XCTAssertEqual(r.totalBytes, delivered)
            XCTAssertEqual(r.emittedBytes, delivered)
            // A legal 285-byte EOF tail matches the observed partial-group byte count.
            let tail = Array(group(groups).prefix(285))
            let tailPackets = packets(tail, size: size, start: groups * slots)
            for (slot, p) in tailPackets.enumerated() {
                let result = r.ingest(p)
                XCTAssertNil(result.failure)
                XCTAssertEqual(result.verifiedBytes, [])
                XCTAssertEqual(r.acceptedNotificationCount, groups * slots + slot + 1)
                XCTAssertEqual(r.observedNotificationCount, groups * slots * 2 + slot + 1)
                XCTAssertEqual(r.pendingPacketCount, slot + 1)
                XCTAssertLessThanOrEqual(r.retainedByteCount, 1080)
            }
            XCTAssertEqual(r.totalBytes, delivered + tail.count)
            XCTAssertEqual(r.emittedBytes, delivered)
            XCTAssertEqual(r.expectedSequence, (groups * slots) % 256)
            XCTAssertEqual(try r.finish(expectedBytes: delivered + tail.count), tail)
            XCTAssertEqual(r.pendingPacketCount, 0)
            XCTAssertEqual(r.acceptedNotificationCount, groups * slots + tailPackets.count)
            XCTAssertEqual(r.retainedByteCount, 0)
        }
    }

    func testQuarantineBlocksThreeGroupsUntilConfirmedWithoutDoubleCounting() throws {
        for size in [20,40,80] {
            var r = AudioReceiver(packetSize: size, streaming: true,
                                  duplicateRecovery: .nackConfirmedRetransmission)
            r.begin()
            let slots = (360 + size - 2) / (size - 1)
            // Exercise quarantine at a wrapped current-group start as well.
            let preceding = 260 / slots + 1
            for n in 0..<preceding {
                for p in packets(group(n), size: size, start: n * slots) {
                    XCTAssertNil(r.ingest(p).failure)
                }
            }
            let start = preceding * slots
            let first = packets(group(preceding), size: size, start: start)
            _ = r.ingest(first[0])
            var bad = first[0]; bad[1] ^= 255
            XCTAssertEqual(r.ingest(bad).verifiedBytes, [])
            for n in 1...2 {
                for p in packets(group(preceding + n), size: size, start: start + n * slots) {
                    XCTAssertEqual(r.ingest(p).verifiedBytes, [])
                }
            }
            for p in first.dropFirst() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            let total = (preceding + 3) * 360
            XCTAssertEqual(r.totalBytes, total)
            XCTAssertEqual(r.emittedBytes, preceding * 360)
            XCTAssertEqual(r.pendingPacketCount, 3 * slots)
            XCTAssertEqual(r.pendingConflictCount, 1)
            XCTAssertThrowsError(try r.finish(expectedBytes: total))
            let nack = r.ingest(first[0]).ack!
            XCTAssertEqual(nack, [8, UInt8(start % 256), 0, 0, 0])
            XCTAssertEqual(r.firstConflictGroupIndex, preceding)
            r.acknowledgementSubmitted(nack)
            for p in first.reversed() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            XCTAssertEqual(r.ingest(first[0]).verifiedBytes, [])
            XCTAssertEqual(r.pendingConflictCount, 1)
            r.acknowledgementSubmitted(nack)
            for p in first.dropFirst().reversed() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            let resolved = r.ingest(first[0])
            XCTAssertEqual(resolved.verifiedBytes, group(preceding) + group(preceding + 1) + group(preceding + 2))
            XCTAssertEqual(resolved.acceptedBytes, 0)
            XCTAssertEqual(r.totalBytes, total)
            XCTAssertEqual(r.acceptedNotificationCount, (preceding + 3) * slots)
            XCTAssertEqual(r.pendingConflictCount, 0)
            XCTAssertEqual(r.recoveredConflictCount, 1)
            XCTAssertEqual(r.firstConflictGroupIndex, nil)
            XCTAssertEqual(r.lastRecoveredGroupIndex, preceding)
            XCTAssertEqual(r.retainedByteCount, 0)
            // A committed old sequence must not be reopened by recovery.
            XCTAssertEqual(r.ingest(bad).verifiedBytes, [])
            XCTAssertEqual(r.ingest(bad).acceptedBytes, 0)
            XCTAssertEqual(r.pendingConflictCount, 0)
            XCTAssertEqual(try r.finish(expectedBytes: total), [])
        }
    }

    func testAllQuarantinedSlotsRetainOnlyOneFreshCandidateEach() throws {
        for size in [20,40,80] {
            var r = AudioReceiver(packetSize: size, streaming: true,
                                  duplicateRecovery: .nackConfirmedRetransmission)
            r.begin()
            let ps = packets(group(0), size: size)
            for p in ps {
                _ = r.ingest(p)
                var bad = p; bad[1] ^= 255
                XCTAssertNil(r.ingest(bad).failure)
            }
            XCTAssertEqual(r.pendingConflictCount, 1)
            XCTAssertEqual(r.totalBytes, 360)
            XCTAssertEqual(r.emittedBytes, 0)
            XCTAssertEqual(r.retainedByteCount, 360)
            r.acknowledgementSubmitted([8,0,0,0,0])
            var fresh = ps
            for index in fresh.indices { fresh[index][1] ^= 127 }
            for p in fresh { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            XCTAssertEqual(r.retainedByteCount, 720) // originals plus one candidate per slot
            for p in fresh { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
            XCTAssertEqual(r.retainedByteCount, 720)
            do {
                _ = try r.finish(expectedBytes: 360)
                preconditionFailure("Unresolved quarantine must not finish")
            } catch {
                XCTAssertEqual(error as? AudioReceiveError, .incomplete)
            }
            r.acknowledgementSubmitted([8,0,0,0,0])
            var delivered: [UInt8] = []
            for p in fresh {
                let result = r.ingest(p)
                XCTAssertEqual(result.acceptedBytes, 0)
                delivered += result.verifiedBytes
            }
            XCTAssertEqual(delivered, fresh.flatMap { Array($0.dropFirst()) })
            XCTAssertEqual(r.recoveredConflictCount, 1)
            XCTAssertEqual(r.pendingConflictCount, 0)
            XCTAssertEqual(r.totalBytes, 360)
            XCTAssertEqual(r.acceptedNotificationCount, ps.count)
            XCTAssertEqual(r.retainedByteCount, 0)
            XCTAssertEqual(try r.finish(expectedBytes: 360), [])
        }
    }

    func testFutureQuarantineNeedsItsOwnCurrentGroupNACK() throws {
        var r = AudioReceiver(streaming: true, duplicateRecovery: .nackConfirmedRetransmission)
        r.begin()
        let future = packets(group(1), start: 10)
        _ = r.ingest(future[0])
        var bad = future[0]; bad[1] ^= 255
        _ = r.ingest(bad)
        r.acknowledgementSubmitted([8,10,0,0,0]) // future is not current
        _ = r.ingest(future[0])
        r.acknowledgementSubmitted([8,0,0,0,0]) // does not cover future slot
        _ = r.ingest(future[0])
        for p in future.dropFirst() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        var delivered: [UInt8] = []
        for p in packets(group(0)) { delivered += r.ingest(p).verifiedBytes }
        XCTAssertEqual(delivered, group(0))
        XCTAssertEqual(r.pendingConflictCount, 1)
        XCTAssertEqual(r.ingest(future[0]).verifiedBytes, [])
        for epoch in 1...2 {
            let nack = r.ingest(future[0]).ack!
            r.acknowledgementSubmitted(nack)
            var recovered: [UInt8] = []
            for p in future.reversed() { recovered += r.ingest(p).verifiedBytes }
            XCTAssertEqual(recovered, epoch == 2 ? group(1) : [])
        }
        XCTAssertEqual(r.totalBytes, 720)
        XCTAssertEqual(try r.finish(expectedBytes: 720), [])
    }

    func testMultipleGroupBarriersPreservePrefixAndBoundCandidates() throws {
        for size in [20,40,80] {
            var r = AudioReceiver(packetSize: size, streaming: true,
                                  duplicateRecovery: .nackConfirmedRetransmission)
            r.begin()
            let slots = (360 + size - 2) / (size - 1)
            for p in packets(group(0), size: size) { _ = r.ingest(p) }
            XCTAssertEqual(r.emittedBytes, 360)
            // All three pending groups are affected; a single conflict invalidates
            // every old slot, including non-conflicting ones with stale payloads.
            for n in 1...3 {
                let old = packets(group(n), size: size, start: n * slots)
                _ = r.ingest(old[0])
                var bad = old[0]; bad[1] ^= 255
                _ = r.ingest(bad)
                for p in old.dropFirst() { _ = r.ingest(p) }
            }
            XCTAssertEqual(r.pendingConflictCount, 3)
            XCTAssertEqual(r.firstConflictGroupIndex, 1)
            XCTAssertEqual(r.totalBytes, 1440)
            XCTAssertEqual(r.retainedByteCount, 1080)
            for n in 1...3 {
                let replacement = group(n + 20)
                let ps = packets(replacement, size: size, start: n * slots)
                let nack: [UInt8] = [8, UInt8((n * slots) % 256), 0, 0, 0]
                // Future submitted NACK does not authorize future candidates.
                if n < 3 {
                    r.acknowledgementSubmitted([8, UInt8(((n + 1) * slots) % 256), 0,0,0])
                }
                for epoch in 1...2 {
                    r.acknowledgementSubmitted(nack)
                    var delivered: [UInt8] = []
                    for p in ps.reversed() {
                        let result = r.ingest(p)
                        XCTAssertNil(result.failure)
                        XCTAssertEqual(result.acceptedBytes, 0)
                        delivered += result.verifiedBytes
                        XCTAssertLessThanOrEqual(r.retainedByteCount, 2160)
                    }
                    XCTAssertEqual(delivered, epoch == 2 ? replacement : [])
                }
                XCTAssertEqual(r.recoveredConflictCount, n)
                XCTAssertEqual(r.lastRecoveredGroupIndex, n)
                XCTAssertEqual(r.firstConflictGroupIndex, n == 3 ? nil : n + 1)
                XCTAssertEqual(r.emittedBytes, (n + 1) * 360)
                XCTAssertEqual(r.totalBytes, 1440)
            }
            XCTAssertEqual(r.acceptedNotificationCount, slots * 4)
            XCTAssertEqual(try r.finish(expectedBytes: 1440), [])
            r.begin()
            XCTAssertEqual(r.firstConflictGroupIndex, nil)
            XCTAssertEqual(r.lastRecoveredGroupIndex, nil)
        }
    }

    func testRecoveryFailureDoesNotRepublishOrDiscardVerifiedPrefix() throws {
        var r = AudioReceiver(streaming: true, duplicateRecovery: .nackConfirmedRetransmission)
        r.begin()
        var prefix: [UInt8] = []
        for p in packets(group(0)) { prefix += r.ingest(p).verifiedBytes }
        XCTAssertEqual(prefix, group(0))
        let ps = packets(group(1), start: 10)
        _ = r.ingest(ps[0]); var bad = ps[0]; bad[1] ^= 1; _ = r.ingest(bad)
        r.acknowledgementSubmitted([8,10,0,0,0])
        for (index, p) in ps.enumerated() {
            let result = r.ingest(p)
            XCTAssertEqual(result.acceptedBytes, index == 0 ? 0 : p.count - 1)
            XCTAssertEqual(result.verifiedBytes, [])
        }
        XCTAssertEqual(r.totalBytes, 720)
        r.acknowledgementSubmitted([8,10,0,0,0])
        for p in ps.dropLast() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        var changed = ps.last!; changed[1] ^= 1
        let failure = r.ingest(changed)
        XCTAssertEqual(failure.failure, "conflictingDuplicate")
        XCTAssertEqual(failure.verifiedBytes, [])
        XCTAssertEqual(r.emittedBytes, 360)
        XCTAssertEqual(r.recoveredConflictCount, 0)
        XCTAssertEqual(r.firstConflictGroupIndex, 1)
        XCTAssertThrowsError(try r.finish(expectedBytes: 720))
        XCTAssertEqual(prefix, group(0))
    }

    func testObservationMetadataCountsEveryIngestAndBeginResets() throws {
        var r = AudioReceiver(packetSize: 20, streaming: true)
        XCTAssertEqual(r.expectedSequence, 0)
        XCTAssertEqual(r.acceptedNotificationCount, 0)
        XCTAssertEqual(r.observedNotificationCount, 0)
        XCTAssertEqual(r.pendingPacketCount, 0)
        XCTAssertEqual(r.ingest([0, 7]).failure, "invalidState")
        XCTAssertEqual(r.observedNotificationCount, 1)
        XCTAssertEqual(r.acceptedNotificationCount, 0)
        r.begin()
        XCTAssertEqual(r.observedNotificationCount, 0)
        let p = packets(group(0), size: 20)[0]
        XCTAssertEqual(r.ingest(p).acceptedBytes, 19)
        XCTAssertEqual(r.ingest(p).acceptedBytes, 0) // identical pending duplicate
        XCTAssertEqual(r.ingest([57, 7]).acceptedBytes, 0) // outside 3-group window
        XCTAssertEqual(r.observedNotificationCount, 3)
        XCTAssertEqual(r.acceptedNotificationCount, 1)
        XCTAssertEqual(r.pendingPacketCount, 1)
        XCTAssertEqual(r.expectedSequence, 0)
        XCTAssertEqual(r.ingest([]).failure, "invalidPacket")
        XCTAssertEqual(r.ingest([1, 7]).failure, "invalidPacket") // sticky, not accepted
        XCTAssertEqual(r.observedNotificationCount, 5)
        XCTAssertEqual(r.acceptedNotificationCount, 1)
        XCTAssertEqual(r.pendingPacketCount, 1)
        XCTAssertThrowsError(try r.finish(expectedBytes: 19))
        XCTAssertEqual(r.observedNotificationCount, 5) // finish is not a notification
        r.begin()
        XCTAssertEqual(r.expectedSequence, 0)
        XCTAssertEqual(r.acceptedNotificationCount, 0)
        XCTAssertEqual(r.observedNotificationCount, 0)
        XCTAssertEqual(r.pendingPacketCount, 0)
        XCTAssertEqual(r.ingest([0, 1]).acceptedBytes, 1)
        XCTAssertEqual(r.ingest([0, 2]).failure, "conflictingDuplicate")
        XCTAssertEqual(r.ingest([1, 3]).failure, "conflictingDuplicate")
        XCTAssertEqual(r.acceptedNotificationCount, 1)
        XCTAssertEqual(r.observedNotificationCount, 3)
        XCTAssertEqual(r.pendingPacketCount, 1)
        r.begin()
        XCTAssertEqual(try r.finish(expectedBytes: 0), [])
        XCTAssertEqual(r.ingest([0, 7]).failure, "invalidState")
        XCTAssertEqual(r.observedNotificationCount, 1)
        XCTAssertEqual(r.acceptedNotificationCount, 0)
        XCTAssertEqual(r.pendingPacketCount, 0)
    }

    func testObservationCountsRejectedConfigurationAndCapacity() {
        var invalid = AudioReceiver(packetSize: 21, streaming: true)
        invalid.begin()
        XCTAssertEqual(invalid.ingest([0, 7]).failure, "invalidConfiguration")
        XCTAssertEqual(invalid.observedNotificationCount, 1)
        XCTAssertEqual(invalid.acceptedNotificationCount, 0)
        XCTAssertEqual(invalid.pendingPacketCount, 0)
        var full = AudioReceiver(packetSize: 20, maxBytes: 19, streaming: true)
        full.begin()
        let packet = [UInt8(0)] + [UInt8](repeating: 1, count: 19)
        XCTAssertEqual(full.ingest(packet).acceptedBytes, 19)
        XCTAssertEqual(full.ingest([1, 2]).failure, "capacityExceeded")
        XCTAssertEqual(full.ingest(packet).failure, "capacityExceeded")
        XCTAssertEqual(full.observedNotificationCount, 3)
        XCTAssertEqual(full.acceptedNotificationCount, 1)
        XCTAssertEqual(full.pendingPacketCount, 1)
        XCTAssertEqual(full.totalBytes, 19)
    }

    func testMissingGroupBlocksFutureAndDrainsThreeInOrderOnce() throws {
        var r = AudioReceiver(streaming: true); r.begin()
        let first = packets(group(0))
        for n in [2, 1] {
            for p in packets(group(n), start: n * 10) {
                XCTAssertEqual(r.ingest(p).verifiedBytes, [])
                XCTAssertLessThanOrEqual(r.retainedByteCount, 1080)
            }
        }
        XCTAssertEqual(r.ingest([30, 99]).acceptedBytes, 0) // fourth group is outside window
        for p in first.dropFirst() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        XCTAssertEqual(r.emittedBytes, 0)
        XCTAssertThrowsError(try r.finish(expectedBytes: r.totalBytes))
        let result = r.ingest(first[0])
        XCTAssertEqual(result.verifiedBytes, group(0) + group(1) + group(2))
        XCTAssertEqual(result.acknowledgements, [[8,0,255,192,0], [8,10,255,192,0], [8,20,255,192,0]])
        XCTAssertEqual(r.emittedBytes, 1080)
        XCTAssertEqual(r.retainedByteCount, 0)
        XCTAssertEqual(r.ingest(first[0]).verifiedBytes, [])
        XCTAssertEqual(try r.finish(expectedBytes: 1080), [])
    }

    func testDrainingKeepsFutureTailBitmapAndOnlyFinishesTail() throws {
        var r = AudioReceiver(streaming: true); r.begin()
        let tail = Array(group(2).prefix(117))
        for p in packets(tail, start: 20) { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        for p in packets(group(1), start: 10) { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        let first = packets(group(0))
        for p in first.dropLast() { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        let result = r.ingest(first.last!)
        XCTAssertEqual(result.verifiedBytes, group(0) + group(1))
        XCTAssertEqual(result.acknowledgements, [[8,0,255,192,0], [8,10,255,192,0], [8,20,224,0,0]])
        XCTAssertEqual(r.totalBytes, 837)
        XCTAssertEqual(r.emittedBytes, 720)
        XCTAssertEqual(r.retainedByteCount, tail.count)
        XCTAssertThrowsError(try r.finish())
        XCTAssertThrowsError(try r.finish(expectedBytes: 836))
        XCTAssertThrowsError(try r.finish(expectedBytes: 838))
        XCTAssertEqual(try r.finish(expectedBytes: 837), tail)
        XCTAssertEqual(r.retainedByteCount, 0)
        XCTAssertEqual(r.ingest([30, 1]).failure, "invalidState")
    }

    func testExactTailLengthsAllModes() throws {
        for size in [20, 40, 80] {
            for length in [1, size - 1, size, 359, 360] {
                var r = AudioReceiver(packetSize: size, streaming: true); r.begin()
                let slots = (360 + size - 2) / (size - 1)
                for p in packets(group(0), size: size) { _ = r.ingest(p) }
                let tail = Array(group(1).prefix(length))
                var deliveredTail: [UInt8] = []
                for p in packets(tail, size: size, start: slots) { deliveredTail += r.ingest(p).verifiedBytes }
                XCTAssertEqual(deliveredTail, length == 360 ? tail : [])
                XCTAssertThrowsError(try r.finish(expectedBytes: 360 + length - 1))
                let final = try r.finish(expectedBytes: 360 + length)
                XCTAssertEqual(final, length == 360 ? [] : tail)
                XCTAssertEqual(r.emittedBytes + final.count, r.totalBytes)
            }
        }
    }

    func testTailGapsAndLaterGroupsCannotEscape() throws {
        var r = AudioReceiver(streaming: true); r.begin()
        _ = r.ingest([1, 7])
        XCTAssertThrowsError(try r.finish(expectedBytes: 1))
        r.begin()
        for p in packets(Array(group(0).prefix(359))) { _ = r.ingest(p) }
        for p in packets(group(1), start: 10) { XCTAssertEqual(r.ingest(p).verifiedBytes, []) }
        XCTAssertEqual(r.emittedBytes, 0)
        XCTAssertThrowsError(try r.finish(expectedBytes: 719))
    }

    func testCumulativeCapacityAndErrorsRemainStickyUntilBegin() throws {
        var r = AudioReceiver(maxBytes: 360, streaming: true); r.begin()
        for p in packets(group(0)) { _ = r.ingest(p) }
        XCTAssertEqual(r.retainedByteCount, 0)
        XCTAssertEqual(r.ingest([10, 1]).failure, "capacityExceeded")
        XCTAssertEqual(r.totalBytes, 360)
        XCTAssertEqual(r.ingest([11, 1]).failure, "capacityExceeded")
        XCTAssertThrowsError(try r.finish(expectedBytes: 360))
        r.begin()
        XCTAssertEqual(r.totalBytes, 0)
        XCTAssertEqual(r.emittedBytes, 0)
        XCTAssertEqual(r.retainedByteCount, 0)
        _ = r.ingest([0, 1])
        XCTAssertEqual(r.ingest([0, 2]).failure, "conflictingDuplicate")
        XCTAssertEqual(r.ingest([1, 3]).failure, "conflictingDuplicate")
        XCTAssertThrowsError(try r.finish(expectedBytes: 1))
        r.begin()
        XCTAssertEqual(r.ingest([]).failure, "invalidPacket")
        XCTAssertEqual(r.ingest([0, 1]).verifiedBytes, [])
        XCTAssertThrowsError(try r.finish(expectedBytes: 0))
        r.begin()
        XCTAssertEqual(try r.finish(expectedBytes: 0), [])
    }

    func testLargeLimitAndLegacyRetainFullAudio() throws {
        var streaming = AudioReceiver(maxBytes: Int.max, streaming: true); streaming.begin()
        for p in packets(group(0)) { XCTAssertNil(streaming.ingest(p).failure) }
        XCTAssertEqual(try streaming.finish(expectedBytes: 360), [])
        var legacy = AudioReceiver(); legacy.begin()
        var delivered: [UInt8] = []
        for p in packets(group(0)) { delivered += legacy.ingest(p).verifiedBytes }
        XCTAssertEqual(delivered, group(0))
        XCTAssertEqual(legacy.retainedByteCount, 360)
        XCTAssertEqual(try legacy.finish(expectedBytes: 360), group(0))
    }
}

#if AUDIO_STREAMING_STANDALONE
@main
struct AudioStreamingTestMain {
    static func main() {
        let cases: [(String, (AudioStreamingTests) -> () throws -> Void)] = [
            ("testTwoHourSyntheticStreamsStayBoundedAcrossWraps", AudioStreamingTests.testTwoHourSyntheticStreamsStayBoundedAcrossWraps),
            ("testQuarantineBlocksThreeGroupsUntilConfirmedWithoutDoubleCounting", AudioStreamingTests.testQuarantineBlocksThreeGroupsUntilConfirmedWithoutDoubleCounting),
            ("testAllQuarantinedSlotsRetainOnlyOneFreshCandidateEach", AudioStreamingTests.testAllQuarantinedSlotsRetainOnlyOneFreshCandidateEach),
            ("testFutureQuarantineNeedsItsOwnCurrentGroupNACK", AudioStreamingTests.testFutureQuarantineNeedsItsOwnCurrentGroupNACK),
            ("testMultipleGroupBarriersPreservePrefixAndBoundCandidates", AudioStreamingTests.testMultipleGroupBarriersPreservePrefixAndBoundCandidates),
            ("testRecoveryFailureDoesNotRepublishOrDiscardVerifiedPrefix", AudioStreamingTests.testRecoveryFailureDoesNotRepublishOrDiscardVerifiedPrefix),
            ("testObservationMetadataCountsEveryIngestAndBeginResets", AudioStreamingTests.testObservationMetadataCountsEveryIngestAndBeginResets),
            ("testObservationCountsRejectedConfigurationAndCapacity", AudioStreamingTests.testObservationCountsRejectedConfigurationAndCapacity),
            ("testMissingGroupBlocksFutureAndDrainsThreeInOrderOnce", AudioStreamingTests.testMissingGroupBlocksFutureAndDrainsThreeInOrderOnce),
            ("testDrainingKeepsFutureTailBitmapAndOnlyFinishesTail", AudioStreamingTests.testDrainingKeepsFutureTailBitmapAndOnlyFinishesTail),
            ("testExactTailLengthsAllModes", AudioStreamingTests.testExactTailLengthsAllModes),
            ("testTailGapsAndLaterGroupsCannotEscape", AudioStreamingTests.testTailGapsAndLaterGroupsCannotEscape),
            ("testCumulativeCapacityAndErrorsRemainStickyUntilBegin", AudioStreamingTests.testCumulativeCapacityAndErrorsRemainStickyUntilBegin),
            ("testLargeLimitAndLegacyRetainFullAudio", AudioStreamingTests.testLargeLimitAndLegacyRetainFullAudio)
        ]
        for (name, method) in cases {
            do { try method(AudioStreamingTests())(); print("PASS \(name)") }
            catch { fatalError("FAIL \(name): \(error)") }
        }
        print("\(cases.count) streaming tests passed")
    }
}
#endif
