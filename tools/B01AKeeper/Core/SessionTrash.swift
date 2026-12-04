import Foundation
import Darwin

public enum SessionTrashError: Error, Equatable, Sendable, LocalizedError {
    case confirmationMismatch, unsafePath, changedSession, busy, unsealed, legacySplit, io
    public var errorDescription: String? {
        switch self {
        case .confirmationMismatch: return "删除确认与所选录音不一致。"
        case .unsafePath: return "录音目录未通过安全检查，请刷新录音库检查状态。"
        case .changedSession: return "录音已发生变化，请刷新后重试。"
        case .busy: return "录音正在处理中，请稍后重试。"
        case .unsealed: return "录音尚未封口，不能移到废纸篓。"
        case .legacySplit: return "旧版跨日录音暂不支持移到废纸篓。"
        case .io: return "移动状态未确认，请检查原录音目录与废纸篓。"
        }
    }
}

/// Explicitly confirmed, local-only, whole-session recoverable removal. Never calls unlink
/// on session contents, cloud/device APIs, or removes the day container.
public enum SessionTrash {
    public typealias Mover = @Sendable (URL) throws -> URL?

    /// Foundation exposes only a path-based trash API. The private staging parent and
    /// repeated fd/path checks reduce, but CANNOT eliminate, malicious same-UID races.
    /// Injected movers are trusted to preserve the whole item and never permanently delete it.
    public static let defaultFileManagerTrash: Mover = { source in
        #if os(macOS)
        var destination: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &destination)
        return destination as URL?
        #else
        throw SessionTrashError.io
        #endif
    }

    @discardableResult public static func moveToTrash(
        session: SessionRecord, root: URL, confirmedSessionID: String,
        mover: Mover = SessionTrash.defaultFileManagerTrash
    ) throws -> URL? {
        do { return try move(session, root: root, confirmation: confirmedSessionID, mover: mover) }
        catch let error as SessionTrashError { throw error }
        catch SessionStorageError.busy { throw SessionTrashError.busy }
        catch SessionStorageError.changedDuringRead { throw SessionTrashError.changedSession }
        catch SessionStorageError.io { throw SessionTrashError.io }
        catch { throw SessionTrashError.unsafePath }
    }

    /// Retain EVERY parent descriptor, including ancestors above the supplied library root.
    /// Unlike canonicalization, openat(O_NOFOLLOW) never accepts user-controlled aliases.
    private static func physical(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(where: { $0 == "." || $0 == ".." }) else { throw SessionTrashError.unsafePath }
        let parts = Array(url.pathComponents.dropFirst())
        if let first = parts.first, ["tmp", "var", "etc"].contains(first) {
            var info = stat()
            let alias = "/" + first
            guard lstat(alias, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFLNK,
                  let target = try? FileManager.default.destinationOfSymbolicLink(atPath: alias),
                  target == "private/" + first || target == "/private/" + first else { throw SessionTrashError.unsafePath }
            return URL(fileURLWithPath: "/private/" + parts.joined(separator: "/"), isDirectory: true)
        }
        return url
    }
    private static func absolute(_ input: URL) throws -> SessionIO.Directory {
        let url = try physical(input)
        let fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SessionTrashError.io }
        var info = stat()
        guard fstat(fd, &info) == 0 else { close(fd); throw SessionTrashError.io }
        var handle = SessionIO.Directory(url: URL(fileURLWithPath: "/"), fd: fd, info: info)
        for name in url.pathComponents.dropFirst() {
            let next = openat(handle.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw SessionTrashError.unsafePath }
            guard fstat(next, &info) == 0 else { close(next); throw SessionTrashError.io }
            handle = SessionIO.Directory(url: handle.url.appendingPathComponent(name, isDirectory: true), fd: next, info: info, parent: handle)
        }
        try SessionIO.checkDirectory(handle)
        return handle
    }

    private static func match(_ directory: SessionIO.Directory, _ record: SessionRecord) throws {
        guard UInt64(directory.device) == record.device, UInt64(directory.inode) == record.inode else { throw SessionTrashError.changedSession }
        for (name, identity) in record.sourceIdentities {
            guard let info = try SessionIO.info(directory, name), SessionIO.regular(info), SessionFileIdentity(info) == identity else { throw SessionTrashError.changedSession }
        }
    }

    /// Validate the entire item without following links (including AI/metadata children).
    private static func tree(_ directory: SessionIO.Directory, depth: Int = 0, count: inout Int) throws {
        guard depth <= 16 else { throw SessionTrashError.unsafePath }
        for name in try SessionIO.names(directory, limit: 10000) {
            count += 1
            guard count <= 10000, let info = try SessionIO.info(directory, name) else { throw SessionTrashError.unsafePath }
            if info.st_mode & S_IFMT == S_IFDIR {
                try tree(SessionIO.child(directory, name), depth: depth + 1, count: &count)
            } else {
                guard SessionIO.regular(info) else { throw SessionTrashError.unsafePath }
            }
        }
        try directory.verify()
    }

    private static func sealed(_ directory: SessionIO.Directory, _ record: SessionRecord) throws {
        guard try SessionIO.info(directory, ".unsealed") == nil,
              try SessionIO.info(directory, "manifest.json") != nil else { throw SessionTrashError.unsealed }
        let manifestFile = try SessionIO.File(directory, "manifest.json")
        let manifest = try SessionIO.json(manifestFile.bounded(65536))
        let legacy = manifest["schemaVersion"] == nil && manifest["sessionID"] == nil && manifest["layout"] == nil
        guard ["complete", "incomplete"].contains(manifest["state"] as? String ?? ""),
              SessionLibrary.flag(manifest, "complete") == (manifest["state"] as? String == "complete") else { throw SessionTrashError.unsealed }
        if legacy {
            // Local whole-directory recovery does not require cloud-upload provenance.
            // Old same-day archives have no version or source identity fields.
            let day = record.directory.deletingLastPathComponent().lastPathComponent
            guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { throw SessionTrashError.unsafePath }
            guard !(try SessionIO.names(directory)).contains(where: { $0.hasSuffix(".part") }) else { throw SessionTrashError.unsealed }
            _ = try SessionLibrary.integer(manifest, "pcmTimelineBytes")
            _ = try SessionLibrary.integer(manifest, "closedPCMCount")
            _ = try SessionLibrary.integer(manifest, "missingPCMFrames")
        } else {
            guard manifest["schemaVersion"] as? Int == 1, manifest["sessionID"] as? String == record.id,
                  record.state == .complete || record.state == .incomplete else { throw SessionTrashError.unsealed }
        }
        let journal = try SessionIO.File(directory, "events.jsonl")
        let data = try journal.bounded(16 * 1024 * 1024)
        guard data.last == 10 else { throw SessionTrashError.unsealed }
        let lines = data.split(separator: 10)
        guard let last = lines.last, NSDictionary(dictionary: try SessionIO.json(Data(last))).isEqual(to: manifest) else { throw SessionTrashError.unsealed }
        guard legacy || manifest["layout"] as? String == ContinuousArchive.Layout.fixedSession.rawValue else { throw SessionTrashError.unsafePath }
        guard let first = lines.first, try SessionIO.json(Data(first))["state"] as? String == "started" else { throw SessionTrashError.unsealed }
        // Even failed/sealed sessions must not refer to external or replaced raw sources.
        for (index, line) in lines.enumerated() {
            let event = try SessionIO.json(Data(line))
            let state = event["state"] as? String ?? ""
            guard index == lines.count - 1 || !["complete", "incomplete"].contains(state) else { throw SessionTrashError.unsealed }
            let source = ["pcm_prefix", "compressed_prefix"].contains(state)
            if legacy && source {
                let day = record.directory.deletingLastPathComponent().lastPathComponent
                guard let name = event["name"] as? String,
                      name.range(of: #"^(pcm-\d{8}\.wav|compressed-\d{8}\.siren)$"#, options: .regularExpression) != nil,
                      event["path"] as? String == day + "/" + record.id + "/" + name,
                      let info = try SessionIO.info(directory, name), SessionIO.regular(info) else { throw SessionTrashError.unsafePath }
            } else {
                guard event["path"] == nil else { throw SessionTrashError.unsafePath }
            }
            if legacy && state == "directory" {
                guard event["day"] as? String == record.directory.deletingLastPathComponent().lastPathComponent else { throw SessionTrashError.legacySplit }
            }
            if !legacy && source && event["fileIdentity"] as? [String: Any] == nil { throw SessionTrashError.unsafePath }
            if let identity = event["fileIdentity"] as? [String: Any] {
                guard let name = event["name"] as? String, SessionIO.component(name),
                      let info = try SessionIO.info(directory, name), SessionIO.regular(info),
                      identity["device"] as? UInt64 == UInt64(info.st_dev), identity["inode"] as? UInt64 == UInt64(info.st_ino),
                      identity["size"] as? Int64 == Int64(info.st_size),
                      identity["mtime"] as? Int64 == Int64(info.st_mtimespec.tv_sec), identity["mtimeNS"] as? Int64 == Int64(info.st_mtimespec.tv_nsec),
                      identity["ctime"] as? Int64 == Int64(info.st_ctimespec.tv_sec), identity["ctimeNS"] as? Int64 == Int64(info.st_ctimespec.tv_nsec) else { throw SessionTrashError.changedSession }
            }
        }
        try manifestFile.verify(); try journal.verify()
    }

    private static func move(_ record: SessionRecord, root: URL, confirmation: String, mover: Mover) throws -> URL? {
        guard confirmation == record.id else { throw SessionTrashError.confirmationMismatch }
        guard !record.isLegacySplit, record.state != .legacySplit, record.directories.count == 1 else { throw SessionTrashError.legacySplit }
        guard root.isFileURL, root.path != "/", SessionLibrary.validSessionName(record.id),
              record.directory.lastPathComponent == record.id, record.directories == [record.directory] else { throw SessionTrashError.unsafePath }
        let library = try absolute(root)
        var rootInfo = stat()
        guard fstat(library.fd, &rootInfo) == 0, rootInfo.st_mode & 0o777 == 0o700 else { throw SessionTrashError.unsafePath }
        let selectedURL = try physical(record.directory)
        let parentURL = selectedURL.deletingLastPathComponent()
        let parent: SessionIO.Directory
        if parentURL.path == library.url.path { parent = library }
        else {
            guard parentURL.deletingLastPathComponent().path == library.url.path,
                  parentURL.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { throw SessionTrashError.unsafePath }
            parent = try SessionIO.child(library, parentURL.lastPathComponent)
        }
        let directory = try SessionIO.child(parent, record.id)
        try match(directory, record)
        // The read-only upload index labels old complete layouts invalidMetadata;
        // sealed() separately permits ONLY the bounded, final legacy deletion format.
        guard record.state == .complete || record.state == .incomplete || record.state == .invalidMetadata else { throw SessionTrashError.unsealed }
        let lock = try SessionArtifactStore(sessionDirectory: directory.url).acquireProcessingLock()
        return try withExtendedLifetime(lock) {
            try lock.verify(); try match(directory, record); try sealed(directory, record)
            var count = 0; try tree(directory, count: &count)
            let stagingName = ".session-trash-" + UUID().uuidString.lowercased()
            // Fresh private staging directory; never adopt an unknown existing directory.
            guard mkdirat(library.fd, stagingName, 0o700) == 0 else { throw SessionTrashError.io }
            let staging = try SessionIO.child(library, stagingName)
            defer {
                // Only our empty staging container, never the day or session contents.
                if (try? staging.verify()) != nil { _ = unlinkat(library.fd, stagingName, AT_REMOVEDIR) }
            }
            try lock.verify(); try match(directory, record); try parent.verify(); try staging.verify()
            guard directory.url.path == selectedURL.path,
                  staging.url.appendingPathComponent(record.id).path.hasPrefix(library.url.path + "/"),
                  try SessionIO.info(staging, record.id) == nil else { throw SessionTrashError.unsafePath }
            guard renameatx_np(parent.fd, record.id, staging.fd, record.id, UInt32(RENAME_EXCL)) == 0 else { throw SessionTrashError.io }
            do {
                let staged = try SessionIO.child(staging, record.id)
                try match(staged, record); try sealed(staged, record)
                var stagedCount = 0; try tree(staged, count: &stagedCount)
                let result: URL?
                do {
                    result = try mover(staged.url)
                    // A mover returning without moving is not success. Never retry it.
                    guard try SessionIO.info(staging, record.id) == nil else { throw SessionTrashError.io }
                } catch {
                    // The mover may already have moved before throwing: never claim otherwise.
                    throw SessionTrashError.io
                }
                return result
            } catch {
                // Best effort rollback ONLY if the staged inode is still ours, and NEVER
                // overwrite a newly created original path. Otherwise preserve staging.
                if let info = try? SessionIO.info(staging, record.id), UInt64(info.st_dev) == record.device, UInt64(info.st_ino) == record.inode,
                   (try? parent.verify()) != nil, (try? staging.verify()) != nil {
                    _ = renameatx_np(staging.fd, record.id, parent.fd, record.id, UInt32(RENAME_EXCL))
                }
                throw error
            }
        }
    }
}
