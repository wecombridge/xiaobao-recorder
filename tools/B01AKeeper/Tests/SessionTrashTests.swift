import Foundation
import XCTest
import Darwin
#if !CONTINUOUS_ARCHIVE_STANDALONE
@testable import KeeperCore
#endif

/// All sessions and the injected trash are synthetic, isolated temporary directories.
final class SessionTrashTests: XCTestCase {
    private func root() throws -> URL {
        let p = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent("SessionTrashTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: p, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return p
    }
    private func archive(_ p: URL, complete: Bool = true, layout: ContinuousArchive.Layout = .fixedSession) throws -> ContinuousArchive {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        let a = try ContinuousArchive(parent: p, segmentSeconds: 1, layout: layout,
            archiveStartDate: Date(timeIntervalSince1970: 1796169599), archiveCalendar: c, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 4040))
        try a.appendPCM(Data(repeating: 0, count: 64640))
        try a.finish(complete: complete, reason: complete ? "finished" : "interrupted")
        return a
    }
    private func mover(_ trash: URL, expected: String) -> SessionTrash.Mover {
        { source in
            // Explicit absolute-path validation before the test's only rename operation.
            guard source.isFileURL, source.path.hasPrefix("/"), source.lastPathComponent == expected,
                  trash.isFileURL, trash.path.hasPrefix("/"), trash.path.contains("SessionTrashTests-") else { throw SessionTrashError.unsafePath }
            let parent = try SessionIO.directory(source.deletingLastPathComponent())
            let destination = try SessionIO.directory(trash)
            guard try SessionIO.info(destination, expected) == nil else { throw SessionTrashError.io }
            // The production processing lock must still be held while the mover executes.
            XCTAssertThrowsError(try SessionArtifactStore(sessionDirectory: source).acquireProcessingLock()) { error in
                XCTAssertEqual(error as? SessionStorageError, .busy)
            }
            guard renameatx_np(parent.fd, expected, destination.fd, expected, UInt32(RENAME_EXCL)) == 0 else { throw SessionTrashError.io }
            return trash.appendingPathComponent(expected)
        }
    }
    private func reject(_ r: SessionRecord, _ p: URL, id: String? = nil, error: SessionTrashError? = nil) {
        XCTAssertThrowsError(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: id ?? r.id, mover: { _ in
            XCTFail("mover must not run"); throw SessionTrashError.io
        })) { actual in
            XCTAssertNotNil(actual as? SessionTrashError)
            if let error { XCTAssertEqual(actual as? SessionTrashError, error) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.directory.path))
    }
    private func legacy(_ p: URL, complete: Bool) throws -> URL {
        let a = try archive(p, complete: complete), directory = a.directory
        func old(_ input: [String: Any]) -> [String: Any] {
            var value = input
            for key in ["schemaVersion", "sessionID", "layout", "fileIdentity"] { value.removeValue(forKey: key) }
            if let name = value["name"] as? String {
                value["path"] = directory.deletingLastPathComponent().lastPathComponent + "/" + directory.lastPathComponent + "/" + name
            }
            return value
        }
        let manifest = try SessionIO.json(Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        let journal = try Data(contentsOf: directory.appendingPathComponent("events.jsonl"))
        var output = Data()
        for line in journal.split(separator: 10) {
            output.append(try SessionIO.encode(old(SessionIO.json(Data(line)))))
            output.append(10)
        }
        try output.write(to: directory.appendingPathComponent("events.jsonl"))
        try SessionIO.encode(old(manifest)).write(to: directory.appendingPathComponent("manifest.json"))
        return directory
    }
    func testLegacySameDayCompleteAndFailedSealedMove() throws {
        for complete in [true, false] {
            let p = try root(), trash = try root(), directory = try legacy(p, complete: complete), neighbor = try archive(p)
            let r = try SessionLibrary.session(at: directory)
            XCTAssertNotNil(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: mover(trash, expected: r.id)))
            XCTAssertTrue(FileManager.default.fileExists(atPath: neighbor.directory.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent(r.id).appendingPathComponent("manifest.json").path))
        }
    }
    func testLegacyPathsAreExactAndNeverExternal() throws {
        for path in ["../outside.wav", "/absolute.wav", "2026-12-02/session-other/pcm-00000000.wav", "2026-12-01/%2e%2e/pcm-00000000.wav", "2026-12-01//pcm-00000000.wav"] {
            let p = try root(), directory = try legacy(p, complete: true)
            let journalURL = directory.appendingPathComponent("events.jsonl")
            let lines = try Data(contentsOf: journalURL).split(separator: 10)
            var output = Data()
            for line in lines {
                var event = try SessionIO.json(Data(line))
                if event["name"] != nil { event["path"] = path }
                output.append(try SessionIO.encode(event)); output.append(10)
            }
            try output.write(to: journalURL)
            reject(try SessionLibrary.session(at: directory), p, error: .unsafePath)
        }
    }
    func testLegacyPartAndNonfinalManifestRefused() throws {
        let p = try root(), directory = try legacy(p, complete: false), r = try SessionLibrary.session(at: directory)
        try Data([0]).write(to: directory.appendingPathComponent("pcm-00000002.wav.part"))
        reject(r, p, error: .unsealed)
        let p2 = try root(), directory2 = try legacy(p2, complete: false), r2 = try SessionLibrary.session(at: directory2)
        let journal = directory2.appendingPathComponent("events.jsonl")
        var bytes = try Data(contentsOf: journal); bytes.append(Data("{\"state\":\"started\"}\n".utf8)); try bytes.write(to: journal)
        reject(r2, p2, error: .unsealed)
    }
    func testCompleteAndFailedSealedMoveWholeSessionAndKeepNeighborAndDay() throws {
        for complete in [true, false] {
            let p = try root(), trash = try root(), a = try archive(p, complete: complete), neighbor = try archive(p)
            let record = try SessionLibrary.session(at: a.directory)
            let result = try SessionTrash.moveToTrash(session: record, root: p, confirmedSessionID: record.id, mover: mover(trash, expected: record.id))
            XCTAssertEqual(result, trash.appendingPathComponent(record.id))
            XCTAssertFalse(FileManager.default.fileExists(atPath: a.directory.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: neighbor.directory.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: a.directory.deletingLastPathComponent().path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: result!.appendingPathComponent("manifest.json").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: result!.appendingPathComponent("compressed-00000000.siren").path))
        }
    }
    func testFlatCompatibility() throws {
        let p = try root(), trash = try root(), a = try archive(p)
        let flat = p.appendingPathComponent(a.directory.lastPathComponent, isDirectory: true)
        // A fixed-layout sealed session also works in the historical flat container.
        try FileManager.default.moveItem(at: a.directory, to: flat)
        let r = try SessionLibrary.session(at: flat)
        XCTAssertNotNil(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: mover(trash, expected: r.id)))
    }
    func testWrongConfirmationAndWrongRoot() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        reject(r, p, id: r.id.uppercased(), error: .confirmationMismatch)
        reject(r, try root(), error: .unsafePath)
        reject(r, URL(fileURLWithPath: "/"), error: .unsafePath)
    }
    func testDirectoryReplacement() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        let saved = a.directory.appendingPathExtension("saved")
        try FileManager.default.moveItem(at: a.directory, to: saved)
        try FileManager.default.createDirectory(at: a.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        reject(r, p, error: .changedSession)
    }
    func testSourceReplacementAndHardlinkAndSymlinkFailClosed() throws {
        for mode in ["replacement", "hardlink", "symlink"] {
            let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
            let file = a.directory.appendingPathComponent("pcm-00000000.wav"), saved = a.directory.appendingPathComponent("saved")
            if mode == "hardlink" { try FileManager.default.linkItem(at: file, to: saved) }
            else {
                try FileManager.default.moveItem(at: file, to: saved)
                if mode == "symlink" { try FileManager.default.createSymbolicLink(at: file, withDestinationURL: saved) }
                else { try Data(contentsOf: saved).write(to: file) }
            }
            reject(r, p)
        }
    }
    func testSymlinkAncestorAndNestedSymlink() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory), aliasParent = try root()
        let alias = aliasParent.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: p)
        let aliased = try SessionLibrary.session(at: a.directory)
        reject(aliased, alias, error: .unsafePath)
        let ai = a.directory.appendingPathComponent("ai")
        try FileManager.default.createDirectory(at: ai, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: ai.appendingPathComponent("link"), withDestinationURL: aliasParent)
        reject(r, p, error: .unsafePath)
    }
    func testProcessingLockBusy() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        let lock = try SessionArtifactStore(sessionDirectory: a.directory).acquireProcessingLock()
        withExtendedLifetime(lock) { reject(r, p, error: .busy) }
    }
    func testUnsealedAndMarkerAndMissingManifestRefused() throws {
        let p = try root(), active = try ContinuousArchive(parent: p, layout: .fixedSession, reserveBytes: 0)
        reject(try SessionLibrary.session(at: active.directory), p, error: .unsealed)
        let a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        try Data().write(to: a.directory.appendingPathComponent(".unsealed"))
        reject(r, p, error: .unsealed)
    }
    func testLegacySplitRefusedWithoutPartialMove() throws {
        let p = try root(); _ = try archive(p, layout: .dailyFolders)
        let r = try XCTUnwrap(SessionLibrary.scan(root: p).first)
        XCTAssertTrue(r.isLegacySplit)
        reject(r, p, error: .legacySplit)
        for directory in r.directories { XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path)) }
    }
    func testMovedThenThrownErrorReportsUncertainAndPreservesTrash() throws {
        let p = try root(), trash = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        let fake = mover(trash, expected: r.id)
        XCTAssertThrowsError(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: { source in
            _ = try fake(source)
            throw SessionTrashError.unsafePath
        })) { error in
            XCTAssertEqual(error as? SessionTrashError, .io)
            XCTAssertTrue(error.localizedDescription.contains("状态未确认"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent(r.id).appendingPathComponent("manifest.json").path))
    }
    func testMoverNoopAndNonPrivateRootRefused() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        XCTAssertThrowsError(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: { _ in nil })) { error in
            XCTAssertEqual(error as? SessionTrashError, .io)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.directory.path))
        XCTAssertEqual(chmod(p.path, 0o755), 0)
        reject(r, p, error: .unsafePath)
        XCTAssertEqual(chmod(p.path, 0o700), 0)
    }
    func testIncompleteSourceReplacementAndMissingFinalManifestRefused() throws {
        let p = try root(), a = try archive(p, complete: false), r = try SessionLibrary.session(at: a.directory)
        let source = a.directory.appendingPathComponent("pcm-00000000.wav"), saved = a.directory.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: source, to: saved)
        try Data(contentsOf: saved).write(to: source)
        reject(r, p, error: .changedSession)
        let p2 = try root(), a2 = try archive(p2), r2 = try SessionLibrary.session(at: a2.directory)
        try FileManager.default.moveItem(at: a2.directory.appendingPathComponent("manifest.json"), to: a2.directory.appendingPathComponent("saved-manifest.json"))
        reject(r2, p2, error: .changedSession)
    }
    func testRollbackNeverOverwritesConcurrentOriginalPath() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        XCTAssertThrowsError(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: { _ in
            try FileManager.default.createDirectory(at: r.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data([42]).write(to: r.directory.appendingPathComponent("neighbor-sentinel"))
            throw SessionTrashError.io
        })) { error in XCTAssertEqual(error as? SessionTrashError, .io) }
        XCTAssertEqual(try Data(contentsOf: r.directory.appendingPathComponent("neighbor-sentinel")), Data([42]))
        let staging = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: p, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".session-trash-") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent(r.id).appendingPathComponent("manifest.json").path))
    }
    func testErrorMessagesAreFixedAndDoNotExposePaths() {
        for error: SessionTrashError in [.confirmationMismatch, .unsafePath, .changedSession, .busy, .unsealed, .legacySplit, .io] {
            XCTAssertFalse(error.localizedDescription.contains("/"))
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
    func testMoverFailureRollsBackWithoutDeletingSession() throws {
        let p = try root(), a = try archive(p), r = try SessionLibrary.session(at: a.directory)
        XCTAssertThrowsError(try SessionTrash.moveToTrash(session: r, root: p, confirmedSessionID: r.id, mover: { _ in throw SessionTrashError.io }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.directory.appendingPathComponent("manifest.json").path))
    }
}
