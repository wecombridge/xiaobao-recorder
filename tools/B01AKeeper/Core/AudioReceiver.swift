/// ACK metadata and newly verified contiguous whole groups of compressed audio.
public struct AudioReceiveResult {
    /// Last ACK for compatibility. Send every entry of acknowledgements, in order.
    public let ack: [UInt8]?
    public let acknowledgements: [[UInt8]]
    /// Newly retained net bytes, excluding sequence byte, group padding and duplicates.
    public let acceptedBytes: Int
    /// Newly confirmed continuous 360-byte groups (at most three), never repeated.
    public let verifiedBytes: [UInt8]
    public let failure: String?
}

public enum AudioReceiveError: Error, Equatable {
    case invalidState, invalidConfiguration, invalidPacket, conflictingDuplicate
    case capacityExceeded, incomplete, lengthMismatch
}

/// Recovery is opt-in: FF01 submission epochs are evidence, not a generation ID.
/// A delayed burst can straddle two submissions, and an old sequence can alias after
/// wrap. Without a device generation token those cases cannot be distinguished from
/// fresh retransmissions; callers requiring absolute attribution must keep .reject.
/// Two complete matching group rounds defend against mixed pending slots, not a
/// device generation/cache guarantee; the device may release cached data on ACK.
public enum AudioDuplicateRecoveryPolicy {
    case reject
    case nackConfirmedRetransmission
}

/// Pure SDK Version1 receiver. packetSize includes the sequence byte (20/40/80).
/// Only call begin() on a new accepted 09 01 session, not on UI Start or repeated 09 01.
/// The caller owns FF12 subscription, FF02 session/length parsing, ACK scheduling,
/// consent, timeouts and decoding. No Bluetooth, I/O, timers or audio logging occur here.
public struct AudioReceiver {
    private let packetSize: Int
    private let maxBytes: Int
    private let streaming: Bool
    private let duplicateRecovery: AudioDuplicateRecoveryPolicy
    private struct Conflict {
        // Original pending slots remain counted reservations, never trusted audio.
        var firstNACKSubmitted = false
        var candidate: [Int: [UInt8]] = [:]
        var confirmationNACKSubmitted = false
        // Round two compares against round one without retaining a second copy.
        var confirmed: Set<Int> = []
    }
    // Keys are absolute group starts, not wrapping wire sequence bytes.
    private var conflicts: [Int: Conflict] = [:]
    /// Unresolved whole groups. The caller owns a non-extending recovery deadline.
    public var pendingConflictCount: Int { conflicts.count }
    /// Earliest currently affected absolute group number; nil after all resolve.
    public var firstConflictGroupIndex: Int? { conflicts.keys.min().map { $0 / groupFrames } }
    /// Successful atomic whole-group recovery events since begin(), not slot count.
    public private(set) var recoveredConflictCount = 0
    /// Absolute group number of the last successful recovery; reset by begin().
    public private(set) var lastRecoveredGroupIndex: Int?
    /// Request a real current-group NACK only at the two group-wide barriers.
    /// A second submission is useful only after every first-round slot is present.
    public var recoveryACKNeeded: Bool {
        guard active, error == nil, let conflict = conflicts[nextFrame] else { return false }
        return !conflict.firstNACKSubmitted
            || (conflict.candidate.count == groupFrames && !conflict.confirmationNACKSubmitted)
    }

    /// Refresh a legal CURRENT-group snapshot at the actual FF01 submission,
    /// not at queue time: queued partials may already be obsolete. bitmap() also
    /// clears the whole group during quarantine. Never OR stale receipt bits.
    /// Completed/other-group ACKs and malformed ACKs are left unchanged.
    public func acknowledgementForSubmission(_ ack: [UInt8]) -> [UInt8] {
        guard active, error == nil, isCurrentAcknowledgement(ack) else { return ack }
        return bitmap()
    }

    /// Only an actually submitted legal ALL-zero current-group ACK opens a round.
    /// A future group cannot borrow it; multiple submissions before the complete
    /// first candidate group never establish the second round.
    public mutating func acknowledgementSubmitted(_ ack: [UInt8]) {
        guard active, error == nil, isCurrentAcknowledgement(ack),
              ack[2] == 0, ack[3] == 0, ack[4] == 0,
              var conflict = conflicts[nextFrame] else { return }
        if !conflict.firstNACKSubmitted {
            conflict.firstNACKSubmitted = true
        } else if conflict.candidate.count == groupFrames {
            conflict.confirmationNACKSubmitted = true
        }
        conflicts[nextFrame] = conflict
    }

    private func isCurrentAcknowledgement(_ ack: [UInt8]) -> Bool {
        guard validConfiguration, ack.count == 5, ack[0] == 8,
              ack[1] == UInt8(nextFrame % 256) else { return false }
        // The remaining bits in the three-byte bitmap are not sequence slots.
        for offset in groupFrames..<24 {
            if ack[2 + offset / 8] & UInt8(1 << (7 - offset % 8)) != 0 { return false }
        }
        return true
    }
    private var active = false
    private var error: AudioReceiveError?
    private var nextFrame = 0
    private var pending: [Int: [UInt8]] = [:]
    // Diagnostic ordinals only; never used for acceptance, ordering or recovery.
    private var pendingFirstSeen: [Int: Int] = [:]
    private var completed: [UInt8] = []
    public private(set) var totalBytes = 0
    /// Whole-group bytes already delivered through verifiedBytes.
    public private(set) var emittedBytes = 0
    /// Sequence byte expected at the start of the next unverified group.
    public var expectedSequence: Int { nextFrame % 256 }
    /// Newly accepted notifications only; duplicates and rejected packets do not count.
    public private(set) var acceptedNotificationCount = 0
    /// All ingest calls since begin(), including rejected/sticky-error calls; saturates at Int.max.
    public private(set) var observedNotificationCount = 0
    /// Number of retained notification payloads, without exposing their contents.
    public var pendingPacketCount: Int { pending.count }
    /// Retained audio payload including quarantine candidates. Streaming retains
    /// three groups of original slots plus at most one same-sized candidate per slot.
    public var retainedByteCount: Int {
        completed.count + pending.values.reduce(0) { $0 + $1.count }
            + conflicts.values.reduce(0) { sum, conflict in
                sum + conflict.candidate.values.reduce(0) { $0 + $1.count }
            }
    }

    public init(packetSize: Int = 40, maxBytes: Int = 400000, streaming: Bool = false,
                duplicateRecovery: AudioDuplicateRecoveryPolicy = .reject) {
        self.packetSize = packetSize
        self.maxBytes = maxBytes
        self.streaming = streaming
        self.duplicateRecovery = duplicateRecovery
    }
    private var validConfiguration: Bool {
        [20,40,80].contains(packetSize) && maxBytes > 0
    }
    private var payloadSize: Int { packetSize - 1 }
    private var groupFrames: Int { (360 + payloadSize - 1) / payloadSize }

    public mutating func begin() {
        active = true
        error = validConfiguration ? nil : .invalidConfiguration
        nextFrame = 0
        pending.removeAll(keepingCapacity: false)
        pendingFirstSeen.removeAll(keepingCapacity: false)
        completed.removeAll(keepingCapacity: false)
        conflicts.removeAll(keepingCapacity: false)
        recoveredConflictCount = 0
        lastRecoveredGroupIndex = nil
        totalBytes = 0
        emittedBytes = 0
        acceptedNotificationCount = 0
        observedNotificationCount = 0
    }

    private func result(_ acks: [[UInt8]] = [], accepted: Int = 0, verified: [UInt8] = [],
                        failure: AudioReceiveError? = nil) -> AudioReceiveResult {
        AudioReceiveResult(ack: acks.last, acknowledgements: acks,
                           acceptedBytes: accepted, verifiedBytes: verified,
                           failure: failure.map { String(describing: $0) })
    }
    private mutating func fail(_ failure: AudioReceiveError) -> AudioReceiveResult {
        error = failure
        return result(failure: failure)
    }
    private func bitmap() -> [UInt8] {
        var ack: [UInt8] = [8, UInt8(nextFrame % 256), 0, 0, 0]
        guard conflicts[nextFrame] == nil else { return ack }
        for offset in 0..<groupFrames where pending[nextFrame + offset] != nil {
            ack[2 + offset / 8] |= UInt8(1 << (7 - offset % 8))
        }
        return ack
    }

    /// Pre-validation metadata only. Absolute positions and rounds are RECEIVER
    /// INFERENCES, never a device generation identity. No bytes or hashes escape.
    public func packetDiagnostic(for packet:[UInt8],uptimeMillis:Int?=nil,lastACKID:Int=0)->AudioBoundaryDiagnostic {
        var n:[String:Int]=["observed_packet":observedNotificationCount == Int.max ? Int.max:observedNotificationCount+1,
            "accepted_packets":acceptedNotificationCount,"received_net_bytes":totalBytes,
            "verified_net_bytes":emittedBytes,"expected_sequence":expectedSequence,"raw_length":packet.count,"last_ack_id":lastACKID]
        n["uptime_ms"]=uptimeMillis
        guard validConfiguration,let sequence=packet.first else{return AudioBoundaryDiagnostic(kind:.packet,numbers:n)}
        n["sequence"]=Int(sequence)
        let distance=(Int(sequence)-nextFrame%256+256)%256
        guard distance<groupFrames*3 else{n["disposition"]=6;return AudioBoundaryDiagnostic(kind:.packet,numbers:n)}
        let index=nextFrame+distance,position=distance%groupFrames,groupStart=index-position
        let limit=position == groupFrames-1 ? 360-position*payloadSize:payloadSize
        let bytes=Array(packet.dropFirst().prefix(limit)),old=pending[index],conflict=conflicts[groupStart]
        n["absolute_slot"]=index;n["absolute_group_start"]=groupStart;n["group_index"]=groupStart/groupFrames;n["slot_offset"]=position
        n["new_net_length"]=bytes.count;n["old_net_length"]=old?.count;n["first_seen_packet"]=pendingFirstSeen[index]
        if let old=old {n["changed_bytes"]=zip(old,bytes).reduce(0){$0+($1.0 == $1.1 ? 0:1)};n["length_delta"]=bytes.count-old.count}
        n["candidate_net_length"]=conflict?.candidate[index]?.count
        n["candidate_slots"]=conflict?.candidate.count ?? 0;n["confirmed_slots"]=conflict?.confirmed.count ?? 0
        n["recovery_phase"]=conflict.map{!$0.firstNACKSubmitted ? 1:($0.confirmationNACKSubmitted ? 4:($0.candidate.count == groupFrames ? 3:2))} ?? 0
        n["disposition"] = !active ? 8:(error != nil ? 9:(packet.count<2 || packet.count>packetSize ? 7:(old==nil ? 0:(old!.count != bytes.count ? 2:(old! != bytes ? 1:3)))))
        return AudioBoundaryDiagnostic(kind:.packet,numbers:n)
    }
    /// Call only at the real owned FF01 submission, after sanitizing the bitmap.
    /// Group/round values are local inferences; the peer supplies no generation ID.
    public func acknowledgementDiagnostic(_ ack:[UInt8],id:Int,uptimeMillis:Int?=nil)->AudioBoundaryDiagnostic {
        var n:[String:Int]=["ack_id":id,"expected_sequence":expectedSequence,"received_net_bytes":totalBytes,"verified_net_bytes":emittedBytes]
        n["uptime_ms"]=uptimeMillis
        guard validConfiguration,ack.count==5,ack[0]==8 else{return AudioBoundaryDiagnostic(kind:.ack,numbers:n)}
        n["ack_group_start"]=Int(ack[1]);n["ack_bitmap_0"]=Int(ack[2]);n["ack_bitmap_1"]=Int(ack[3]);n["ack_bitmap_2"]=Int(ack[4])
        let back=(nextFrame%256-Int(ack[1])+256)%256
        if back<=nextFrame {
            let inferred=nextFrame-back
            if inferred%groupFrames==0 {
                n["inferred_ack_group_start_abs"]=inferred
                if let c=conflicts[inferred] {
                    n["inferred_round"]=(c.confirmationNACKSubmitted || c.candidate.count==groupFrames) ? 2:1
                    n["candidate_slots"]=c.candidate.count;n["confirmed_slots"]=c.confirmed.count
                }
            }
        }
        return AudioBoundaryDiagnostic(kind:.ack,numbers:n)
    }

    /// Returns a current-group bitmap even on a duplicate/out-of-window packet.
    /// The 3-group modular window and MSB-first ACK match both inspected SDKs.
    /// Errors are sticky until begin(); verifiedBytes never crosses a missing group.
    public mutating func ingest(_ packet: [UInt8]) -> AudioReceiveResult {
        if observedNotificationCount < Int.max { observedNotificationCount += 1 }
        guard active else { return result(failure: .invalidState) }
        if let error { return result(failure: error) }
        guard packet.count >= 2, packet.count <= packetSize else { return fail(.invalidPacket) }
        let distance = (Int(packet[0]) - nextFrame % 256 + 256) % 256
        guard distance < groupFrames * 3 else { return result([bitmap()]) }
        let index = nextFrame + distance
        let position = distance % groupFrames
        let limit = position == groupFrames - 1 ? 360 - position * payloadSize : payloadSize
        let bytes = Array(packet.dropFirst().prefix(limit))
        let groupStart = index - position
        var accepted = 0
        if let old = pending[index] {
            guard old.count == bytes.count else { return fail(.conflictingDuplicate) }
            if conflicts[groupStart] == nil {
                guard old != bytes else { return result([bitmap()]) }
                guard duplicateRecovery == .nackConfirmedRetransmission else {
                    return fail(.conflictingDuplicate)
                }
                // Neither old nor the triggering copy is a fresh candidate. Quarantine
                // the entire absolute group, including all other old pending slots.
                conflicts[groupStart] = Conflict()
                return result([bitmap()])
            }
        } else {
            // Validate fresh recovery payloads before creating a counted reservation.
            if conflicts[groupStart]?.firstNACKSubmitted == true && bytes.count != limit {
                return fail(.conflictingDuplicate)
            }
            // A short packet is allowed only as the last actual notification of a tail.
            for (other, value) in pending where other >= groupStart && other < groupStart + groupFrames {
                if (other < index && value.count < payloadSize) || (other > index && bytes.count < limit) {
                    return fail(.invalidPacket)
                }
            }
            guard bytes.count <= maxBytes - totalBytes else { return fail(.capacityExceeded) }
            pending[index] = bytes
            pendingFirstSeen[index] = observedNotificationCount
            acceptedNotificationCount += 1 // Reservation counted once, even in quarantine.
            totalBytes += bytes.count
            accepted = bytes.count
        }
        if var conflict = conflicts[groupStart] {
            guard conflict.firstNACKSubmitted else { return result([bitmap()], accepted: accepted) }
            // Recover only complete canonical 360B groups. A partial terminal group
            // cannot be padded, expanded beyond its reservation, or guessed into one.
            guard bytes.count == limit else { return fail(.conflictingDuplicate) }
            if let candidate = conflict.candidate[index] {
                // Disagreement is immediately fatal in either round, even for a slot
                // that never conflicted originally. No latest/majority voting.
                guard candidate == bytes else { return fail(.conflictingDuplicate) }
                if conflict.confirmationNACKSubmitted { conflict.confirmed.insert(index) }
            } else {
                conflict.candidate[index] = bytes
            }
            if conflict.confirmed.count == groupFrames {
                // Atomic replacement: no group may drain with an old/new slot mix.
                for offset in 0..<groupFrames {
                    let slot = groupStart + offset
                    pending[slot] = conflict.candidate[slot]!
                }
                conflicts.removeValue(forKey: groupStart)
                recoveredConflictCount += 1
                lastRecoveredGroupIndex = groupStart / groupFrames
            } else {
                conflicts[groupStart] = conflict
                return result([bitmap()], accepted: accepted)
            }
        }
        var acks: [[UInt8]] = []
        var verified: [UInt8] = []
        while conflicts[nextFrame] == nil && (0..<groupFrames).allSatisfy({ pending[nextFrame + $0] != nil }) {
            let isFull = (0..<groupFrames).allSatisfy { offset in
                let expected = offset == groupFrames - 1 ? 360 - offset * payloadSize : payloadSize
                return pending[nextFrame + offset]!.count == expected
            }
            // A tail may occupy every sequence slot yet contain fewer than 360 bytes.
            guard isFull else { break }
            acks.append(bitmap()) // ACK uses the old group start, before advancing.
            for offset in 0..<groupFrames {
                verified += pending.removeValue(forKey: nextFrame + offset)!
                pendingFirstSeen.removeValue(forKey:nextFrame + offset)
            }
            nextFrame += groupFrames
        }
        emittedBytes += verified.count
        if !streaming { completed += verified }
        if acks.isEmpty || !pending.isEmpty { acks.append(bitmap()) }
        return result(acks, accepted: accepted, verified: verified)
    }

    /// Pass FF02 0B's UInt32LE total net length. Without a total, only whole groups
    /// are returned. Streaming returns only the strictly confirmed tail, never the
    /// whole groups already delivered by ingest(); legacy returns the entire audio.
    /// Failed completeness checks remain recoverable for retransmits. Does not
    /// decode, infer padding in a partial group, or synthesize missing bytes.
    public mutating func finish(expectedBytes: Int? = nil) throws -> [UInt8] {
        guard active else { throw AudioReceiveError.invalidState }
        if let error { throw error }
        guard conflicts.isEmpty else { throw AudioReceiveError.incomplete }
        if let expectedBytes {
            guard expectedBytes >= 0, expectedBytes <= maxBytes else { throw AudioReceiveError.lengthMismatch }
            guard totalBytes == expectedBytes else { throw AudioReceiveError.lengthMismatch }
        } else if !pending.isEmpty {
            throw AudioReceiveError.incomplete
        }
        // Whole groups have already drained; at most one terminal partial group
        // may remain. A short group followed by another group is not a valid tail.
        guard pending.count <= groupFrames else { throw AudioReceiveError.incomplete }
        var audio = completed
        for offset in 0..<pending.count {
            guard let bytes = pending[nextFrame + offset] else { throw AudioReceiveError.incomplete }
            audio += bytes
        }
        // Subtraction avoids overflow even when maxBytes is Int.max.
        let delivered = streaming ? emittedBytes : 0
        guard delivered <= totalBytes, audio.count == totalBytes - delivered else {
            throw AudioReceiveError.incomplete
        }
        active = false
        pending.removeAll(keepingCapacity: false)
        pendingFirstSeen.removeAll(keepingCapacity: false)
        completed.removeAll(keepingCapacity: false)
        return audio
    }
}
