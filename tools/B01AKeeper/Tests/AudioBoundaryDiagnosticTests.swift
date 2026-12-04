import XCTest
@testable import KeeperCore

final class AudioBoundaryDiagnosticTests: XCTestCase {
    private let nonnegativeKeys = [
        "uptime_ms", "observed_packet", "accepted_packets", "received_net_bytes",
        "verified_net_bytes", "absolute_slot", "absolute_group_start", "group_index",
        "first_seen_packet", "last_ack_id", "ack_id", "inferred_ack_group_start_abs"
    ]
    private let boundedKeys: [(String, ClosedRange<Int>)] = [
        ("sequence", 0...255), ("expected_sequence", 0...255),
        ("ack_group_start", 0...255), ("ack_bitmap_0", 0...255),
        ("ack_bitmap_1", 0...255), ("ack_bitmap_2", 0...255),
        ("raw_length", 0...65536), ("new_net_length", 0...80),
        ("old_net_length", 0...80), ("candidate_net_length", 0...80),
        ("changed_bytes", 0...80), ("length_delta", -80...80),
        ("recovery_phase", 0...4), ("inferred_round", 0...2),
        ("candidate_slots", 0...19), ("confirmed_slots", 0...19),
        ("slot_offset", 0...19), ("disposition", 0...9)
    ]

    func testUnknownKeysAreDroppedEvenWhenValuesAreIntegers() {
        let object = AudioBoundaryDiagnostic(kind: .packet, numbers: [
            "payload": 123, "hash": 123, "name": 1, "audio": 1,
            "device_name": 1, "event": 99, "Sequence": 2, "sequence": 3
        ]).exportObject
        XCTAssertEqual(Set(object.keys), ["event", "sequence"])
        XCTAssertEqual(object["sequence"] as? Int, 3)
    }

    func testAllBoundedKeysAcceptEndpointsAndRejectOutsideTheirRanges() {
        for (key, range) in boundedKeys {
            for value in [range.lowerBound, range.upperBound] {
                let object = AudioBoundaryDiagnostic(kind: .packet, numbers: [key: value]).exportObject
                XCTAssertEqual(object[key] as? Int, value, key)
            }
            for value in [range.lowerBound - 1, range.upperBound + 1, Int.min, Int.max] {
                let object = AudioBoundaryDiagnostic(kind: .ack, numbers: [key: value]).exportObject
                XCTAssertNil(object[key], "\(key)=\(value)")
            }
        }
    }

    func testOtherAllowlistedKeysAcceptEveryNonnegativeInt() {
        for key in nonnegativeKeys {
            for value in [0, 1, Int.max] {
                XCTAssertEqual(AudioBoundaryDiagnostic(kind: .packet, numbers: [key: value])
                    .exportObject[key] as? Int, value, key)
            }
            for value in [-1, Int.min] {
                XCTAssertNil(AudioBoundaryDiagnostic(kind: .packet, numbers: [key: value])
                    .exportObject[key], key)
            }
        }
    }

    func testNegativeLengthDeltaSurvivesAndInputIsCopied() {
        var numbers = ["length_delta": -79, "sequence": 1]
        let record = AudioBoundaryDiagnostic(kind: .packet, numbers: numbers)
        numbers["sequence"] = 9
        XCTAssertEqual(record.exportObject["length_delta"] as? Int, -79)
        XCTAssertEqual(record.exportObject["sequence"] as? Int, 1)
        var exported = record.exportObject
        exported["sequence"] = 42
        XCTAssertEqual(record.exportObject["sequence"] as? Int, 1)
    }

    func testEventsAreFixedAndBothValueTypesAreSendable() {
        func requireSendable<T: Sendable>(_ value: T) {}
        requireSendable(AudioBoundaryDiagnostic.Kind.packet)
        requireSendable(AudioBoundaryDiagnostic(kind: .ack, numbers: [:]))
        XCTAssertEqual(AudioBoundaryDiagnostic(kind: .packet, numbers: ["event": 1])
            .exportObject["event"] as? String, "packet_received")
        XCTAssertEqual(AudioBoundaryDiagnostic(kind: .ack, numbers: [:])
            .exportObject["event"] as? String, "audio_ack_submitted")
    }

    func testRingPreservesChronologyAcrossRepeatedWraps() {
        var ring = AudioPacketDiagnosticRing(capacity: 3)
        XCTAssertTrue(ring.exportObjects.isEmpty)
        for i in 0..<10 {
            ring.append(AudioBoundaryDiagnostic(kind: .packet, numbers: ["observed_packet": i]))
            XCTAssertEqual(ring.exportObjects.compactMap { $0["observed_packet"] as? Int },
                           Array(max(0, i - 2)...i))
        }
    }

    func testResetClearsWrappedRingAndAllowsReuse() {
        var ring = AudioPacketDiagnosticRing(capacity: 2)
        for i in 0..<5 { ring.append(AudioBoundaryDiagnostic(kind: .packet, numbers: ["ack_id": i])) }
        ring.reset()
        ring.reset()
        XCTAssertTrue(ring.exportObjects.isEmpty)
        ring.append(AudioBoundaryDiagnostic(kind: .ack, numbers: ["ack_id": 8]))
        XCTAssertEqual(ring.exportObjects.count, 1)
        XCTAssertEqual(ring.exportObjects.first?["ack_id"] as? Int, 8)
        XCTAssertEqual(ring.exportObjects.first?["event"] as? String, "audio_ack_submitted")
    }

    func testCapacityOneAndNonpositiveCapacitiesUseOneSlot() {
        for capacity in [1, 0, -1, Int.min] {
            var ring = AudioPacketDiagnosticRing(capacity: capacity)
            ring.append(AudioBoundaryDiagnostic(kind: .packet, numbers: ["ack_id": 1]))
            ring.append(AudioBoundaryDiagnostic(kind: .ack, numbers: ["ack_id": 2]))
            XCTAssertEqual(ring.exportObjects.count, 1)
            XCTAssertEqual(ring.exportObjects.first?["ack_id"] as? Int, 2)
        }
    }

    func testDefaultAndOversizedCapacitiesAreHardCappedAt512() {
        for requestedCapacity in [nil, 512, 513, Int.max] as [Int?] {
            var ring = requestedCapacity.map { AudioPacketDiagnosticRing(capacity: $0) }
                ?? AudioPacketDiagnosticRing()
            for i in 0..<600 {
                ring.append(AudioBoundaryDiagnostic(kind: .packet, numbers: ["ack_id": i]))
            }
            XCTAssertEqual(ring.exportObjects.count, 512)
            XCTAssertEqual(ring.exportObjects.compactMap { $0["ack_id"] as? Int }, Array(88..<600))
        }
    }
}
