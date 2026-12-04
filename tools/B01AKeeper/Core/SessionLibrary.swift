import Foundation
import CoreFoundation
import Darwin

struct SessionFileIdentity: Equatable, Sendable {
    let device: UInt64, inode: UInt64, size: Int64, mtime: Int64, mtimeNS: Int64, ctime: Int64, ctimeNS: Int64
    init(_ info: stat) {
        device = UInt64(info.st_dev); inode = UInt64(info.st_ino); size = Int64(info.st_size)
        mtime = Int64(info.st_mtimespec.tv_sec); mtimeNS = Int64(info.st_mtimespec.tv_nsec)
        ctime = Int64(info.st_ctimespec.tv_sec); ctimeNS = Int64(info.st_ctimespec.tv_nsec)
    }
}

public struct SessionRecord: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable { case complete, incomplete, unsealed, invalidMetadata, unsafePath, legacySplit }
    public let id: String
    /// Bootstrap metadata directory; legacy split members are separately exposed.
    public let directory: URL
    public let directories: [URL]
    public let startedAt: Date
    public let durationSeconds: Double
    public let segmentCount: Int
    public let isComplete: Bool
    public var complete: Bool { isComplete }
    public let hasGaps: Bool
    public let isLegacySplit: Bool
    public let state: State
    public let title: String
    /// Metadata/stat eligibility only. A cloud caller MUST also use merge()'s fully verified result.
    public var canProcess: Bool { state == .complete && isComplete && !hasGaps && !isLegacySplit }
    /// Presence is not provenance/format validation and MUST NOT authorize cloud upload.
    public let mergedAudioURL: URL?
    public var hasMergedAudio: Bool { mergedAudioURL != nil }
    let device: UInt64
    let inode: UInt64
    let sourceIdentities: [String: SessionFileIdentity]
}

struct SessionSegment {
    let name: String
    let pcmBytes: Int64
    let sourceStartFrame: Int64
    let info: stat
}
struct SessionInspection {
    let directory: SessionIO.Directory
    let manifestFile: SessionIO.File
    let journalFile: SessionIO.File
    let manifest: [String: Any]
    let segments: [SessionSegment]
    let compressed: [(String, stat)]
    let totalPCMBytes: Int64
    var sourceIdentities: [String: SessionFileIdentity] {
        var result = [manifestFile.name: SessionFileIdentity(manifestFile.initial), journalFile.name: SessionFileIdentity(journalFile.initial)]
        for segment in segments { result[segment.name] = SessionFileIdentity(segment.info) }
        for (name, info) in compressed { result[name] = SessionFileIdentity(info) }
        return result
    }
    func verify() throws {
        try directory.verify(); try manifestFile.verify(); try journalFile.verify()
        for segment in segments {
            guard let current = try SessionIO.info(directory, segment.name), SessionIO.regular(current), SessionIO.same(current, segment.info) else { throw SessionStorageError.changedDuringRead }
        }
        for (name, info) in compressed {
            guard let current = try SessionIO.info(directory, name), SessionIO.regular(current), SessionIO.same(current, info) else { throw SessionStorageError.changedDuringRead }
        }
    }
}

/// Explicit, local, read-only indexing. Never creates folders, rewrites manifests,
/// renames old sessions, opens WAV content or starts any recorder/network work.
public enum SessionLibrary {
    static func validSessionName(_ name: String) -> Bool {
        guard name.hasPrefix("session-") else { return false }
        let uuid = String(name.dropFirst(8))
        return UUID(uuidString: uuid)?.uuidString.lowercased() == uuid
    }
    private static func dayName(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }
    static func integer(_ object: [String: Any], _ key: String) throws -> Int64 {
        guard let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue >= 0, value.doubleValue < Double(Int64.max),
              value.doubleValue.rounded(.towardZero) == value.doubleValue else { throw SessionStorageError.invalidMetadata }
        return value.int64Value
    }
    static func flag(_ object: [String: Any], _ key: String) -> Bool {
        guard let value = object[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value.boolValue
    }
    public static func scan(root: URL) throws -> [SessionRecord] {
        let handle = try SessionIO.directory(root)
        var grouped: [String: [SessionRecord]] = [:]
        let topNames = try SessionIO.names(handle, limit: 10000)
        var count = 0
        for name in topNames {
            if validSessionName(name) {
                let record = describe(parent: handle, name: name)
                grouped[name, default: []].append(record); count += 1
            } else if dayName(name), let day = try? SessionIO.child(handle, name) {
                for session in try SessionIO.names(day, limit: 10000) where validSessionName(session) {
                    let record = describe(parent: day, name: session)
                    grouped[session, default: []].append(record); count += 1
                }
            }
            guard count <= 10000 else { throw SessionStorageError.limitExceeded }
        }
        try handle.verify()
        return grouped.values.map { records in
            guard records.count > 1 else { return records[0] }
            // Prefer the member with metadata as the bootstrap, never move anything.
            let ordered = records.sorted {
                if $0.segmentCount != $1.segmentCount { return $0.segmentCount > $1.segmentCount }
                return $0.directory.path < $1.directory.path
            }
            let first = ordered[0]
            return SessionRecord(id: first.id, directory: first.directory, directories: records.map(\.directory).sorted { $0.path < $1.path },
                                 startedAt: records.map(\.startedAt).min()!, durationSeconds: records.map(\.durationSeconds).max()!,
                                 segmentCount: first.segmentCount, isComplete: first.isComplete,
                                 hasGaps: records.contains { $0.hasGaps }, isLegacySplit: true, state: .legacySplit,
                                 title: first.title, mergedAudioURL: nil, device: first.device, inode: first.inode, sourceIdentities: [:])
        }.sorted { $0.startedAt == $1.startedAt ? $0.id < $1.id : $0.startedAt > $1.startedAt }
    }
    /// Convenience for a just-stopped session. Still metadata/stat only.
    public static func session(at directory: URL) throws -> SessionRecord {
        guard validSessionName(directory.lastPathComponent) else { throw SessionStorageError.unsafePath }
        let parent = try SessionIO.directory(directory.deletingLastPathComponent())
        return describe(parent: parent, name: directory.lastPathComponent)
    }
    private static func describe(parent: SessionIO.Directory, name: String) -> SessionRecord {
        let url = parent.url.appendingPathComponent(name, isDirectory: true)
        var start = Date(timeIntervalSince1970: 0), duration = 0.0, segments = 0, complete = false, gaps = false
        var state: SessionRecord.State = .unsealed, device: UInt64 = 0, inode: UInt64 = 0
        var title = url.deletingLastPathComponent().lastPathComponent + " 录音", merged: URL?
        var identities: [String: SessionFileIdentity] = [:]
        do {
            let directory = try SessionIO.child(parent, name)
            device = UInt64(directory.device); inode = UInt64(directory.inode)
            if let manifestInfo = try SessionIO.info(directory, "manifest.json") {
                guard SessionIO.regular(manifestInfo) else { throw SessionStorageError.unsafePath }
                do {
                    let manifest = try SessionIO.json(SessionIO.File(directory, "manifest.json").bounded(65536))
                    if let epoch = manifest["captureStartDate"] as? Double ?? manifest["timestamp"] as? Double, epoch.isFinite { start = Date(timeIntervalSince1970: epoch) }
                    duration = Double(try integer(manifest, "pcmTimelineBytes")) / 32000
                    segments = Int(try integer(manifest, "closedPCMCount"))
                    gaps = try integer(manifest, "missingPCMFrames") > 0
                    complete = flag(manifest, "complete") && manifest["state"] as? String == "complete"
                    state = complete && !gaps ? .complete : .incomplete
                    // Only the versioned fixed layout is automatically processable.
                    if complete && !gaps { identities = try inspect(directory).sourceIdentities }
                } catch {
                    state = .invalidMetadata; complete = false
                }
            } else if let journalInfo = try SessionIO.info(directory, "events.jsonl"), SessionIO.regular(journalInfo) {
                // Reading only a bounded prefix permits display of active sessions without following growing files.
                let file = try SessionIO.File(directory, "events.jsonl")
                let prefix = try file.read(offset: 0, count: Int(min(file.initial.st_size, 4096)))
                if let end = prefix.firstIndex(of: 10), let event = try? SessionIO.json(prefix.prefix(upTo: end)),
                   let epoch = event["captureStartDate"] as? Double ?? event["timestamp"] as? Double, epoch.isFinite { start = Date(timeIntervalSince1970: epoch) }
            }
            if let audio = try SessionIO.info(directory, "audio.wav"), SessionIO.regular(audio), audio.st_size > 44 { merged = url.appendingPathComponent("audio.wav") }
            if let metadata = try? SessionIO.child(directory, "metadata") {
                let revisions = try SessionIO.names(metadata, limit: 4096).filter { $0.range(of: #"^title-\d{8}\.json$"#, options: .regularExpression) != nil }
                if let last = revisions.last, let object = try? SessionIO.json(SessionIO.File(metadata, last).bounded(4096)),
                   object["schemaVersion"] as? Int == 1, let value = object["title"] as? String,
                   !value.isEmpty, value.utf8.count <= 512, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { title = value }
            }
        } catch { state = .unsafePath; complete = false }
        return SessionRecord(id: name, directory: url, directories: [url], startedAt: start, durationSeconds: duration,
                             segmentCount: segments, isComplete: complete, hasGaps: gaps, isLegacySplit: false,
                             state: state, title: title, mergedAudioURL: merged, device: device, inode: inode, sourceIdentities: identities)
    }
    private static func matchesRecordedIdentity(_ event: [String: Any], _ info: stat) -> Bool {
        guard let identity = event["fileIdentity"] as? [String: Any] else { return false }
        return identity["device"] as? UInt64 == UInt64(info.st_dev) && identity["inode"] as? UInt64 == UInt64(info.st_ino) &&
            identity["size"] as? Int64 == Int64(info.st_size) &&
            identity["mtime"] as? Int64 == Int64(info.st_mtimespec.tv_sec) && identity["mtimeNS"] as? Int64 == Int64(info.st_mtimespec.tv_nsec) &&
            identity["ctime"] as? Int64 == Int64(info.st_ctimespec.tv_sec) && identity["ctimeNS"] as? Int64 == Int64(info.st_ctimespec.tv_nsec)
    }
    static func inspect(_ directory: SessionIO.Directory) throws -> SessionInspection {
        let manifestFile = try SessionIO.File(directory, "manifest.json")
        let manifest = try SessionIO.json(manifestFile.bounded(65536))
        guard manifest["schemaVersion"] as? Int == 1, manifest["layout"] as? String == ContinuousArchive.Layout.fixedSession.rawValue,
              manifest["sessionID"] as? String == directory.url.lastPathComponent,
              manifest["state"] as? String == "complete", flag(manifest, "complete"), flag(manifest, "callerConfirmedTailAndDecode"),
              flag(manifest, "countsMatch"), flag(manifest, "timelineCountsMatch"), manifest["reason"] as? String == "finished",
              try integer(manifest, "missingPCMFrames") == 0 else { throw SessionStorageError.incompleteSession }
        let total = try integer(manifest, "totalPCMBytes"), compressedTotal = try integer(manifest, "totalCompressedBytes")
        guard total > 0, total % 640 == 0, compressedTotal > 0, compressedTotal % 40 == 0,
              compressedTotal <= Int64.max / 16, compressedTotal * 16 == total,
              try integer(manifest, "pcmTimelineBytes") == total else { throw SessionStorageError.invalidMetadata }
        let journal = try SessionIO.File(directory, "events.jsonl")
        let data = try journal.bounded(16 * 1024 * 1024)
        guard data.last == 10 else { throw SessionStorageError.invalidMetadata }
        let lines = data.split(separator: 10, omittingEmptySubsequences: false).dropLast()
        guard !lines.isEmpty, lines.count <= 100000 else { throw SessionStorageError.limitExceeded }
        var pcm: [SessionSegment] = [], raw: [(String, stat)] = [], pcmCount: Int64 = 0, rawCount: Int64 = 0
        for (index, line) in lines.enumerated() {
            guard !line.isEmpty, line.count <= 16384 else { throw SessionStorageError.invalidMetadata }
            let event = try SessionIO.json(Data(line))
            guard let state = event["state"] as? String else { throw SessionStorageError.invalidMetadata }
            if index == 0 { guard state == "started" else { throw SessionStorageError.invalidMetadata } }
            if index == lines.count - 1 {
                guard NSDictionary(dictionary: event).isEqual(to: manifest) else { throw SessionStorageError.invalidMetadata }
            } else if state == "complete" || state == "incomplete" { throw SessionStorageError.invalidMetadata }
            switch state {
            case "started": guard index == 0 else { throw SessionStorageError.invalidMetadata }
            case "complete": guard index == lines.count - 1 else { throw SessionStorageError.invalidMetadata }
            case "pcm_prefix":
                let expected = String(format: "pcm-%08lld.wav", Int64(pcm.count))
                guard event["name"] as? String == expected, event["path"] == nil,
                      try integer(event, "sourceStartFrame") == pcmCount / 640 else { throw SessionStorageError.invalidMetadata }
                let size = try integer(event, "pcmBytes")
                guard size > 0, size % 640 == 0, size <= 600 * 32000, size <= total - pcmCount,
                      let info = try SessionIO.info(directory, expected), SessionIO.regular(info), matchesRecordedIdentity(event, info), info.st_size == size + 44 else { throw SessionStorageError.invalidMetadata }
                pcm.append(SessionSegment(name: expected, pcmBytes: size, sourceStartFrame: pcmCount / 640, info: info)); pcmCount += size
            case "compressed_prefix":
                let expected = String(format: "compressed-%08lld.siren", Int64(raw.count))
                guard event["name"] as? String == expected, event["path"] == nil,
                      let info = try SessionIO.info(directory, expected), SessionIO.regular(info), matchesRecordedIdentity(event, info), info.st_size > 0,
                      info.st_size % 40 == 0, info.st_size <= 600 * 2000, info.st_size <= compressedTotal - rawCount else { throw SessionStorageError.invalidMetadata }
                raw.append((expected, info)); rawCount += info.st_size
            default: throw SessionStorageError.invalidMetadata
            }
        }
        guard pcmCount == total, rawCount == compressedTotal,
              Int64(pcm.count) == (try integer(manifest, "closedPCMCount")),
              Int64(raw.count) == (try integer(manifest, "closedCompressedCount")) else { throw SessionStorageError.invalidMetadata }
        let names = try SessionIO.names(directory)
        let expected = Set(pcm.map(\.name) + raw.map { $0.0 })
        guard !names.contains(where: { $0.hasSuffix(".part") || (($0.hasPrefix("pcm-") || $0.hasPrefix("compressed-")) && !expected.contains($0)) }) else { throw SessionStorageError.invalidMetadata }
        let result = SessionInspection(directory: directory, manifestFile: manifestFile, journalFile: journal, manifest: manifest,
                                       segments: pcm, compressed: raw, totalPCMBytes: total)
        try result.verify()
        return result
    }
}
