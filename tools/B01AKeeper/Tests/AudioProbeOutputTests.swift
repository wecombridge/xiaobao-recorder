import Foundation
import Darwin
#if !AUDIO_PROBE_OUTPUT_STANDALONE
import XCTest
@testable import KeeperCore
#endif

private enum OutputAssertion: Error { case failed(String) }
private func outputRequire(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !condition() { throw OutputAssertion.failed(label) }
}

/// Synthetic metadata only. No device, microphone, real logs, payload or auth access.
private func syntheticProbeReport() throws -> Data {
    var numbers: [String: Int] = [:]
    for key in ["sequence", "expected_sequence", "ack_group_start", "ack_bitmap_0", "ack_bitmap_1", "ack_bitmap_2"] { numbers[key] = 255 }
    numbers["raw_length"] = 65536
    for key in ["new_net_length", "old_net_length", "candidate_net_length", "changed_bytes", "length_delta"] { numbers[key] = 80 }
    numbers["recovery_phase"] = 4; numbers["inferred_round"] = 2
    for key in ["candidate_slots", "confirmed_slots", "slot_offset"] { numbers[key] = 19 }
    numbers["disposition"] = 9
    for key in ["uptime_ms", "observed_packet", "accepted_packets", "received_net_bytes", "verified_net_bytes", "absolute_slot", "absolute_group_start", "group_index", "first_seen_packet", "last_ack_id", "ack_id", "inferred_ack_group_start_abs"] { numbers[key] = Int.max }
    var ring = AudioPacketDiagnosticRing()
    for index in 0..<512 { ring.append(AudioBoundaryDiagnostic(kind: index.isMultiple(of: 2) ? .packet : .ack, numbers: numbers)) }
    let controls = (0..<64).map { _ in
        ControlDiagnostic(event: "receiver_recovered", now: 1_000_000, opcode: 255, urgent: true, success: true,
            warningAge: 1_000_000, writeOwner: "audio", ackDepth: 24, errorDomain: String(repeating: "Z", count: 64),
            errorCode: Int.max, appRequested: true, recordAction: 6, declaredBytes: Int(UInt32.max), startConfirmed: true,
            sessionSeen: true, pendingConflicts: 57, recoveredConflicts: Int.max, ackGroups: 12,
            receivedBytes: Int(UInt32.max), verifiedBytes: Int(UInt32.max), conflictGroup: Int(UInt32.max), lastRecoveredGroup: Int(UInt32.max))!.exportObject
    }
    let report: [String: Any] = ["schema": 1, "probe": "explicit_authorized_native_audio", "reason": "recording_finalized",
        "requested_seconds": 900, "requested_segment_seconds": 600, "source_identity_confirmed": false,
        "authorized_request_is_not_evidence": true, "record_attempted": false, "duration_stop_deadline_fired": false,
        "overall_deadline_fired": false, "actual_evidence": ["received_net_bytes": Int.max, "pcm_saved_bytes": Int.max],
        "actual_pcm_seconds": 0, "actual_length_checks_passed": false, "duration_criteria_met": false,
        "sustained_pre_stop_transport_observed": false, "hardware_capture_checks_passed": false,
        "speech_or_microphone_source_verified": false, "battery_first_observed": "unknown", "battery_last_observed": "unknown",
        "elapsed_wall_seconds": 0, "actual_start_submitted_seconds_after_launch": NSNull(),
        "agent_stop_requested_seconds_after_start": NSNull(), "recording_directory_name": NSNull(),
        "control_timeline": controls, "first_recording_failure": NSNull(), "packet_boundary_window": ring.exportObjects,
        "packet_boundary_mapping_is_inferred": true, "packet_boundary_contains_audio_or_hashes": false]
    return try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
}

private struct OutputFixture {
    let root: URL
    let report: URL
    init(mode: mode_t = 0o700) throws {
        root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent("audio-probe-output-tests-" + UUID().uuidString, isDirectory: true)
        report = root.appendingPathComponent("report.json")
        try outputRequire(mkdir(root.path, mode) == 0, "create unique owned test directory")
        try outputRequire(chmod(root.path, mode) == 0, "set exact directory permissions")
    }
    func request(report override: URL? = nil) throws -> AudioProbeRequest {
        try AudioProbeRequest.parse(["--authorized-audio-test", "--audio-test-consent=record-current-window", "--audio-test-folder", root.path,
            "--audio-test-report", (override ?? report).path])!
    }
    /// Every rename destination/source is validated immediately before mutation. No cleanup/deletes.
    func checkedRename(_ from: URL, _ to: URL) throws {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedBase = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath().path
        try outputRequire(root.path.hasPrefix("/private/tmp/audio-probe-output-tests-") &&
            resolvedRoot == resolvedBase + "/" + root.lastPathComponent, "intended generated root")
        for path in [from, to] {
            let parent = path.deletingLastPathComponent().resolvingSymlinksInPath().path
            let resolved = parent + "/" + path.lastPathComponent
            try outputRequire(parent == resolvedRoot && resolved.hasPrefix(resolvedRoot + "/") &&
                ["report.json", "retained.json"].contains(path.lastPathComponent), "rename only owned intended descendants")
            if FileManager.default.fileExists(atPath: path.path) {
                try outputRequire(path.resolvingSymlinksInPath().path == resolved, "existing rename target resolves to intended descendant")
            }
        }
        try outputRequire(rename(from.path, to.path) == 0, "rename own test file")
    }
}
private func mustReject(_ action: () throws -> Void) throws {
    do { try action() } catch is AudioProbeOutput.Failure { return }
    throw OutputAssertion.failed("writer accepted unsafe operation")
}
private func fileSize(_ url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.size] as! NSNumber).intValue
}
private func checkLargeReport() throws {
    let data = try syntheticProbeReport()
    try outputRequire(data.count > 65536 && data.count < 1_048_576, "bounded report reproduces old cap")
    let fixture = try OutputFixture()
    let writer = try AudioProbeOutput.prepare(fixture.request())
    #if AUDIO_PROBE_OUTPUT_RED
    try mustReject { try writer.commit(data) }
    try outputRequire(fileSize(fixture.report) == 0, "64KB rejection leaves report empty")
    print("RED_ORIGINAL_64KB_REJECTED bytes=\(data.count) reportBytes=0 rows=512 controls=64")
    #else
    try writer.commit(data)
    let readback = try Data(contentsOf: fixture.report)
    try outputRequire(readback == data, "identical bytes, no truncation")
    let object = try JSONSerialization.jsonObject(with: readback) as! [String: Any]
    try outputRequire((object["packet_boundary_window"] as! [[String: Any]]).count == 512, "all 512 rows")
    try outputRequire((object["control_timeline"] as! [[String: Any]]).count == 64, "all 64 controls")
    for (url, mode) in [(fixture.root, 0o700), (fixture.report, 0o600)] {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        try outputRequire((attrs[.posixPermissions] as! NSNumber).intValue == mode, "exact secure permissions")
    }
    try mustReject { try writer.commit(Data("second".utf8)) }
    try outputRequire(Data(contentsOf: fixture.report) == data, "second commit cannot overwrite")
    print("GREEN_REPORT_ROUNDTRIP bytes=\(data.count) rows=512 controls=64 identicalBytes=true report0600=true directory0700=true")
    #endif
}
#if !AUDIO_PROBE_OUTPUT_RED
private func checkOutputGuards() throws {
    let fixture = try OutputFixture()
    let writer = try AudioProbeOutput.prepare(fixture.request())
    try mustReject { try writer.commit(Data(repeating: 0, count: 1_048_577)) }
    try outputRequire(fileSize(fixture.report) == 0, "oversize leaves zero bytes")
    try writer.commit(Data(repeating: 1, count: 1_048_576))
    try outputRequire(fileSize(fixture.report) == 1_048_576, "inclusive 1MB boundary")
    try mustReject { _ = try AudioProbeOutput.prepare(fixture.request()) }
    let insecure = try OutputFixture(mode: 0o755)
    try mustReject { _ = try AudioProbeOutput.prepare(insecure.request()) }
    let outside = fixture.root.appendingPathComponent("child/report.json")
    try mustReject { _ = try AudioProbeOutput.prepare(fixture.request(report: outside)) }
    // Existing regular/symlink reports cannot be prepared, even when target is local.
    let existing = try OutputFixture()
    try Data("sentinel".utf8).write(to: existing.report)
    try mustReject { _ = try AudioProbeOutput.prepare(existing.request()) }
    try outputRequire(Data(contentsOf: existing.report) == Data("sentinel".utf8), "existing file untouched")
    for attack in ["replacement", "symlink", "hardlink", "mode", "nonempty"] {
        let f = try OutputFixture()
        let output = try AudioProbeOutput.prepare(f.request())
        let retained = f.root.appendingPathComponent("retained.json")
        if attack == "replacement" || attack == "symlink" {
            try f.checkedRename(f.report, retained)
            if attack == "replacement" { try Data("replacement-sentinel".utf8).write(to: f.report) }
            else { try outputRequire(symlink(retained.path, f.report.path) == 0, "create own symlink") }
        } else if attack == "hardlink" {
            try outputRequire(link(f.report.path, retained.path) == 0, "create own hardlink")
        } else if attack == "mode" {
            try outputRequire(chmod(f.report.path, 0o644) == 0, "change own file mode")
        } else { try Data("preexisting".utf8).write(to: f.report) }
        try mustReject { try output.commit(Data("must-not-write".utf8)) }
        if attack == "replacement" || attack == "symlink" {
            try outputRequire(fileSize(retained) == 0, "original descriptor unchanged after path attack")
        }
        if attack == "replacement" { try outputRequire(Data(contentsOf: f.report) == Data("replacement-sentinel".utf8), "replacement untouched") }
        if attack == "symlink" { try mustReject { _ = try AudioProbeOutput.prepare(f.request()) } }
        if attack == "hardlink" || attack == "mode" { try outputRequire(fileSize(f.report) == 0, "attack leaves empty report") }
        if attack == "nonempty" { try outputRequire(Data(contentsOf: f.report) == Data("preexisting".utf8), "nonempty untouched") }
    }
    // Empty commits are still single-use, independently of the inode's zero size.
    let empty = try OutputFixture()
    let emptyWriter = try AudioProbeOutput.prepare(empty.request())
    try emptyWriter.commit(Data())
    try mustReject { try emptyWriter.commit(Data()) }
    print("GREEN_SECURITY_GUARDS capBoundary oversize existing mode parent replacement symlink nlink nonempty emptySingleUse")
}
private final class OutputSuccessCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
private func checkConcurrentOutput() throws {
    let f = try OutputFixture()
    let writer = try AudioProbeOutput.prepare(f.request())
    let counter = OutputSuccessCounter()
    let data = Data(repeating: 42, count: 131072)
    DispatchQueue.concurrentPerform(iterations: 32) { _ in
        if (try? writer.commit(data)) != nil { counter.increment() }
    }
    try outputRequire(counter.value == 1, "exactly one concurrent commit succeeds")
    try outputRequire(Data(contentsOf: f.report) == data, "no interleaving concurrent writes")
    print("GREEN_CONCURRENCY attempts=32 successes=1 identicalBytes=true")
}
#endif
#if AUDIO_PROBE_OUTPUT_STANDALONE
@main struct AudioProbeOutputStandalone {
    static func main() {
        do {
            try checkLargeReport()
            #if !AUDIO_PROBE_OUTPUT_RED
            try checkOutputGuards(); try checkConcurrentOutput()
            #endif
            print("AUDIO_PROBE_OUTPUT_TESTS_PASSED")
        } catch { print("AUDIO_PROBE_OUTPUT_TESTS_FAILED \(error)"); exit(1) }
    }
}
#else
final class AudioProbeOutputTests: XCTestCase {
    func testLargeSyntheticMetadataRoundtrip() throws { try checkLargeReport() }
    func testFilesystemAndSizeGuards() throws { try checkOutputGuards() }
    func testConcurrentCommitIsSingleUse() throws { try checkConcurrentOutput() }
}
#endif
