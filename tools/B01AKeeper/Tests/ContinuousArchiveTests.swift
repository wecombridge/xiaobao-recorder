import Foundation
import XCTest
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

final class ContinuousArchiveTests: XCTestCase {
    private func parent() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ContinuousArchiveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    private func files(_ archive: ContinuousArchive, _ suffix: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: archive.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    }
    private func u32(_ data: Data, _ offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << UInt32(8 * $1) }
    }
    func testExactSegmentsAndWAVSamples() throws {
        let archive = try ContinuousArchive(parent: parent(), segmentSeconds: 1, reserveBytes: 0)
        let compressed = (0..<4040).map { UInt8($0 % 251) }
        let pcm = Data((0..<64640).map { UInt8($0 % 253) })
        try archive.appendCompressed(compressed)
        try archive.appendPCM(pcm)
        XCTAssertEqual(archive.closedPCMCount, 2)
        try archive.finish(complete: true, reason: "finished")
        let siren = try files(archive, ".siren")
        XCTAssertEqual(try siren.map { try Data(contentsOf: $0).count }, [2000, 2000, 40])
        XCTAssertEqual(try siren.reduce(Data()) { try $0 + Data(contentsOf: $1) }, Data(compressed))
        let wavs = try files(archive, ".wav")
        XCTAssertEqual(wavs.count, 3)
        var samples = Data()
        for (index, url) in wavs.enumerated() {
            let wav = try Data(contentsOf: url)
            let size = index < 2 ? 32000 : 640
            XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
            XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
            XCTAssertEqual(u32(wav, 4), UInt32(36 + size))
            XCTAssertEqual(u32(wav, 24), 16000)
            XCTAssertEqual(u32(wav, 28), 32000)
            XCTAssertEqual(u32(wav, 40), UInt32(size))
            XCTAssertEqual(wav.count, size + 44)
            samples.append(wav.dropFirst(44))
        }
        XCTAssertEqual(samples, pcm)
        XCTAssertEqual(archive.totalCompressedBytes, 4040)
        XCTAssertEqual(archive.totalPCMBytes, 64640)
        XCTAssertEqual(archive.latestPCMURL?.resolvingSymlinksInPath(), wavs.last?.resolvingSymlinksInPath())
    }
    func testRejectAlignmentWithoutWriting() throws {
        let archive = try ContinuousArchive(parent: parent(), reserveBytes: 0)
        XCTAssertThrowsError(try archive.appendCompressed([1]))
        XCTAssertThrowsError(try archive.appendPCM(Data([1])))
        XCTAssertEqual(archive.totalCompressedBytes, 0)
        XCTAssertEqual(archive.totalPCMBytes, 0)
        try archive.finish(complete: false, reason: "cancelled")
    }
    func testPermissionsAndUniqueSession() throws {
        let p = try parent()
        let a = try ContinuousArchive(parent: p, segmentSeconds: 1, reserveBytes: 0)
        let b = try ContinuousArchive(parent: p, reserveBytes: 0)
        XCTAssertNotEqual(a.directory, b.directory)
        try a.appendCompressed(Array(repeating: 7, count: 40))
        try a.appendPCM(Data(repeating: 8, count: 640))
        try a.finish(complete: true, reason: "finished")
        let mode = try FileManager.default.attributesOfItem(atPath: a.directory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)
        for url in try FileManager.default.contentsOfDirectory(at: a.directory, includingPropertiesForKeys: nil) {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        try b.finish(complete: false, reason: "cancelled")
    }
    func testExistingDestinationAndSymlinkNeverOverwritten() throws {
        for symbolic in [false, true] {
            let a = try ContinuousArchive(parent: parent(), segmentSeconds: 1, reserveBytes: 0)
            let target = a.directory.appendingPathComponent("compressed-00000000.siren")
            let sentinel = a.directory.appendingPathComponent("sentinel")
            try Data([99]).write(to: sentinel)
            if symbolic { try FileManager.default.createSymbolicLink(at: target, withDestinationURL: sentinel) }
            else { try Data([99]).write(to: target) }
            XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 1, count: 2000)))
            XCTAssertEqual(try Data(contentsOf: target), Data([99]))
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([99]))
        }
    }
    func testSpaceFailureRetainsClosedPrefixAndIncompleteManifest() throws {
        var available: Int64 = 1_000_000
        let a = try ContinuousArchive(parent: parent(), segmentSeconds: 1, reserveBytes: 100, spaceAvailable: { available })
        try a.appendCompressed(Array(repeating: 3, count: 2000))
        try a.appendPCM(Data(repeating: 4, count: 32000))
        available = 100
        XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 3, count: 40)))
        try a.finish(complete: false, reason: "disk_space")
        XCTAssertEqual(try files(a, ".siren").count, 1)
        XCTAssertEqual(try files(a, ".wav").count, 1)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        XCTAssertEqual(json["complete"] as? Bool, false)
        XCTAssertEqual(json["totalPCMBytes"] as? Int, 32000)
    }
    func testEmptySessionCannotClaimComplete() throws {
        let a = try ContinuousArchive(parent: parent(), reserveBytes: 0)
        XCTAssertThrowsError(try a.finish(complete: true, reason: "finished")) {
            XCTAssertEqual($0 as? ContinuousArchive.Error, .inconsistentStreams)
        }
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        XCTAssertEqual(json["complete"] as? Bool, false)
        XCTAssertEqual(json["state"] as? String, "incomplete")
        let b = try ContinuousArchive(parent: parent(), reserveBytes: 0)
        XCTAssertNoThrow(try b.finish(complete: false, reason: "cancelled"))
    }
    func testCannotClaimCompleteWithMismatchedPCM() throws {
        let a = try ContinuousArchive(parent: parent(), reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 40))
        try a.appendPCM(Data(repeating: 0, count: 638))
        XCTAssertThrowsError(try a.finish(complete: true, reason: "finished"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        XCTAssertEqual(json["complete"] as? Bool, false)
        XCTAssertThrowsError(try a.appendPCM(Data([0, 0])))
    }
    func testNewPartSymlinksAreRejected() throws {
        for name in ["compressed-00000000.siren.part", "pcm-00000000.wav.part"] {
            let a = try ContinuousArchive(parent: parent(), reserveBytes: 0)
            let sentinel = a.directory.appendingPathComponent("sentinel")
            try Data([99]).write(to: sentinel)
            try FileManager.default.createSymbolicLink(at: a.directory.appendingPathComponent(name), withDestinationURL: sentinel)
            if name.hasPrefix("compressed") {
                XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 0, count: 40)))
            } else {
                XCTAssertThrowsError(try a.appendPCM(Data([0, 0])))
            }
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([99]))
            try a.finish(complete: false, reason: "io_error")
        }
    }
    func testIncompleteTailAndReasonPrivacy() throws {
        let a = try ContinuousArchive(parent: parent(), segmentSeconds: 2, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 1, count: 4040))
        try a.appendPCM(Data(repeating: 2, count: 64640))
        try a.finish(complete: false, reason: "sensitive-device-name-123")
        XCTAssertEqual(try files(a, ".siren").map { try Data(contentsOf: $0).count }, [4000, 40])
        XCTAssertEqual(try files(a, ".wav").map { try Data(contentsOf: $0).count }, [64044, 684])
        let metadata = try String(contentsOf: a.directory.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertFalse(metadata.contains("sensitive"))
        XCTAssertTrue(metadata.contains("unspecified"))
        let json = try JSONSerialization.jsonObject(with: Data(metadata.utf8)) as! [String: Any]
        XCTAssertEqual(json["complete"] as? Bool, false)
        XCTAssertEqual(json["countsMatch"] as? Bool, true)
        XCTAssertThrowsError(try a.finish(complete: true, reason: "finished"))
    }
    func testCapacityFailureIsFiniteAndStopsFutureWrites() throws {
        var fail = false
        struct ProbeError: Swift.Error {}
        let a = try ContinuousArchive(parent: parent(), reserveBytes: 0, spaceAvailable: {
            if fail { throw ProbeError() }
            return 1_000_000
        })
        try a.appendCompressed(Array(repeating: 0, count: 40))
        fail = true
        XCTAssertThrowsError(try a.appendPCM(Data([0, 0]))) {
            XCTAssertEqual($0 as? ContinuousArchive.Error, .capacityUnavailable)
        }
        XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 0, count: 40))) {
            XCTAssertEqual($0 as? ContinuousArchive.Error, .failed)
        }
        try a.finish(complete: false, reason: "disk_space")
        XCTAssertEqual(try files(a, ".siren").count, 1)
    }
    func testFailureCannotBeOverriddenByMatchingCounts() throws {
        var available: Int64 = 1_000_000
        let a = try ContinuousArchive(parent: parent(), segmentSeconds: 1, reserveBytes: 0, spaceAvailable: { available })
        try a.appendCompressed(Array(repeating: 0, count: 2000))
        try a.appendPCM(Data(repeating: 0, count: 32000))
        available = 0
        XCTAssertThrowsError(try a.appendCompressed(Array(repeating: 0, count: 40)))
        XCTAssertThrowsError(try a.finish(complete: true, reason: "finished"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: a.directory.appendingPathComponent("manifest.json"))) as! [String: Any]
        XCTAssertEqual(json["complete"] as? Bool, false)
        XCTAssertEqual(json["countsMatch"] as? Bool, true)
    }
    func testExistingManifestIsNotOverwritten() throws {
        let a = try ContinuousArchive(parent: parent(), reserveBytes: 0)
        let manifest = a.directory.appendingPathComponent("manifest.json")
        try Data([99]).write(to: manifest)
        XCTAssertThrowsError(try a.finish(complete: false, reason: "cancelled"))
        XCTAssertEqual(try Data(contentsOf: manifest), Data([99]))
    }
    func testInvalidConfigurationAndInitialCapacityFailure() throws {
        let p = try parent()
        XCTAssertThrowsError(try ContinuousArchive(parent: p, segmentSeconds: 0))
        XCTAssertThrowsError(try ContinuousArchive(parent: p, segmentSeconds: Int.max))
        XCTAssertThrowsError(try ContinuousArchive(parent: p, reserveBytes: -1))
        XCTAssertThrowsError(try ContinuousArchive(parent: p, reserveBytes: 100, spaceAvailable: { 99 })) {
            XCTAssertEqual($0 as? ContinuousArchive.Error, .insufficientSpace)
        }
    }
    func testLongStreamHasConstantStoredStructure() throws {
        let a = try ContinuousArchive(parent: parent(), segmentSeconds: 1, reserveBytes: 0)
        let fields = Mirror(reflecting: a).children.count
        for _ in 0..<120 {
            try a.appendCompressed(Array(repeating: 0, count: 2000))
            try a.appendPCM(Data(repeating: 0, count: 32000))
        }
        XCTAssertEqual(Mirror(reflecting: a).children.count, fields)
        for child in Mirror(reflecting: a).children {
            XCTAssertNotEqual(Mirror(reflecting: child.value).displayStyle, .collection, "No stored history arrays")
        }
        XCTAssertEqual(a.closedPCMCount, 120)
        try a.finish(complete: true, reason: "finished")
    }
}
