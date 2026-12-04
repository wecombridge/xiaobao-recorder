/// Allowlisted integer metadata only; never stores packet bytes, hashes, or caller strings.
public struct AudioBoundaryDiagnostic: Sendable {
    public enum Kind: Sendable {
        case packet
        case ack
    }

    private let kind: Kind
    private let numbers: [String: Int]

    public init(kind: Kind, numbers: [String: Int]) {
        self.kind = kind
        self.numbers = numbers.filter { key, value in
            switch key {
            case "sequence", "expected_sequence", "ack_group_start",
                 "ack_bitmap_0", "ack_bitmap_1", "ack_bitmap_2":
                return (0...255).contains(value)
            case "raw_length":
                return (0...65536).contains(value)
            case "new_net_length", "old_net_length", "candidate_net_length", "changed_bytes":
                return (0...80).contains(value)
            case "length_delta":
                return (-80...80).contains(value)
            case "recovery_phase":
                return (0...4).contains(value)
            case "inferred_round":
                return (0...2).contains(value)
            case "candidate_slots", "confirmed_slots", "slot_offset":
                return (0...19).contains(value)
            case "disposition":
                return (0...9).contains(value)
            case "uptime_ms", "observed_packet", "accepted_packets", "received_net_bytes",
                 "verified_net_bytes", "absolute_slot", "absolute_group_start", "group_index",
                 "first_seen_packet", "last_ack_id", "ack_id", "inferred_ack_group_start_abs":
                return value >= 0
            default:
                return false
            }
        }
    }

    public var exportObject: [String: Any] {
        var object: [String: Any] = numbers.mapValues { $0 as Any }
        switch kind {
        case .packet: object["event"] = "packet_received"
        case .ack: object["event"] = "audio_ack_submitted"
        }
        return object
    }
}

/// In-memory fixed-capacity ring. Appending does not export or serialize records.
public struct AudioPacketDiagnosticRing {
    private var records: [AudioBoundaryDiagnostic?]
    private var nextIndex = 0
    private var count = 0

    public init(capacity: Int = 512) {
        records = Array(repeating: nil, count: max(1, min(512, capacity)))
    }

    public mutating func append(_ record: AudioBoundaryDiagnostic) {
        records[nextIndex] = record
        nextIndex = (nextIndex + 1) % records.count
        count = min(count + 1, records.count)
    }

    public mutating func reset() {
        records = Array(repeating: nil, count: records.count)
        nextIndex = 0
        count = 0
    }

    public var exportObjects: [[String: Any]] {
        let oldestIndex = count == records.count ? nextIndex : 0
        return (0..<count).compactMap { offset in
            records[(oldestIndex + offset) % records.count]?.exportObject
        }
    }
}
