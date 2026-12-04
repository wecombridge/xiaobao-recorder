import Foundation
import Darwin

public enum SessionStorageError: Swift.Error, Equatable, Sendable {
    case unsafePath, io, alreadyExists, invalidMetadata, incompleteSession, legacySplit
    case invalidWAV, riffLimitExceeded, invalidArtifact, busy, changedDuringRead, limitExceeded
}

/// Descriptor-relative storage primitives shared by the read-only library and local merger.
/// No helper resolves user-controlled links or deletes a failed output.
enum SessionIO {
    typealias Directory = RecordingFolders.DirectoryHandle
    static func component(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") && name.utf8.count <= 255
    }
    static func directory(_ url: URL) throws -> Directory {
        let result = try RecordingFolders.openDirectory(url)
        try checkDirectory(result)
        return result
    }
    static func checkDirectory(_ directory: Directory) throws {
        try directory.verify()
        var info = stat()
        guard fstat(directory.fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw SessionStorageError.unsafePath }
    }
    static func child(_ parent: Directory, _ name: String) throws -> Directory {
        guard component(name) else { throw SessionStorageError.unsafePath }
        try checkDirectory(parent)
        let fd = openat(parent.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SessionStorageError.unsafePath }
        var info = stat()
        guard fstat(fd, &info) == 0 else { Darwin.close(fd); throw SessionStorageError.io }
        let result = Directory(url: parent.url.appendingPathComponent(name, isDirectory: true), fd: fd, info: info, parent: parent)
        try checkDirectory(result)
        return result
    }
    static func names(_ directory: Directory, limit: Int = 100_000) throws -> [String] {
        try directory.verify()
        // A new open file description prevents readdir's offset from affecting the retained fd.
        let fd = openat(directory.fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SessionStorageError.io }
        guard let stream = fdopendir(fd) else { Darwin.close(fd); throw SessionStorageError.io }
        defer { closedir(stream) }
        var result: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { result.append(name) }
            guard result.count <= limit else { throw SessionStorageError.limitExceeded }
            errno = 0
        }
        guard errno == 0 else { throw SessionStorageError.io }
        try directory.verify()
        return result.sorted()
    }
    static func info(_ directory: Directory, _ name: String) throws -> stat? {
        guard component(name) else { throw SessionStorageError.unsafePath }
        try directory.verify()
        var info = stat()
        if fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        guard errno == ENOENT else { throw SessionStorageError.io }
        return nil
    }
    static func regular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
    }
    static func same(_ a: stat, _ b: stat, content: Bool = true) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && (!content ||
            (a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
             a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec))
    }
    final class File {
        let directory: Directory
        let name: String
        let fd: Int32
        let initial: stat
        init(_ directory: Directory, _ name: String, create: Bool = false) throws {
            guard component(name) else { throw SessionStorageError.unsafePath }
            try checkDirectory(directory)
            let flags = create ? O_RDWR | O_CREAT | O_EXCL : O_RDONLY
            let fd = openat(directory.fd, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw errno == EEXIST ? SessionStorageError.alreadyExists : SessionStorageError.unsafePath }
            var info = stat()
            guard fstat(fd, &info) == 0, regular(info), (!create || fchmod(fd, 0o600) == 0) else { Darwin.close(fd); throw SessionStorageError.unsafePath }
            var path = stat()
            guard fstatat(directory.fd, name, &path, AT_SYMLINK_NOFOLLOW) == 0, regular(path), same(info, path, content: !create) else {
                Darwin.close(fd); throw SessionStorageError.changedDuringRead
            }
            self.directory = directory; self.name = name; self.fd = fd; self.initial = info
        }
        deinit { Darwin.close(fd) }
        func verify(content: Bool = true, at name: String? = nil) throws {
            try directory.verify()
            var path = stat(), handle = stat()
            guard fstatat(directory.fd, name ?? self.name, &path, AT_SYMLINK_NOFOLLOW) == 0,
                  fstat(fd, &handle) == 0, regular(path), regular(handle),
                  same(initial, path, content: content), same(initial, handle, content: content) else { throw SessionStorageError.changedDuringRead }
        }
        func read(offset: Int64, count: Int) throws -> Data {
            guard offset >= 0, count >= 0 else { throw SessionStorageError.io }
            var result = Data(count: count)
            try result.withUnsafeMutableBytes { raw in
                var position = 0
                while position < count {
                    let n = pread(fd, raw.baseAddress!.advanced(by: position), count - position, off_t(offset) + off_t(position))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw SessionStorageError.io }
                    position += n
                }
            }
            return result
        }
        func bounded(_ limit: Int) throws -> Data {
            guard initial.st_size >= 0, initial.st_size <= limit else { throw SessionStorageError.limitExceeded }
            let data = try read(offset: 0, count: Int(initial.st_size))
            try verify()
            return data
        }
    }
    static func json(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SessionStorageError.invalidMetadata }
        return object
    }
    static func encode(_ value: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(value) else { throw SessionStorageError.invalidMetadata }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
    static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SessionStorageError.io }
                offset += n
            }
        }
    }
    @discardableResult static func atomic(_ directory: Directory, name: String, writer: (File) throws -> Void) throws -> URL {
        guard component(name) else { throw SessionStorageError.unsafePath }
        guard try info(directory, name) == nil else { throw SessionStorageError.alreadyExists }
        let file = try File(directory, name + ".part", create: true)
        try writer(file)
        try file.verify(content: false)
        guard fsync(file.fd) == 0 else { throw SessionStorageError.io }
        try file.verify(content: false)
        guard renameatx_np(directory.fd, file.name, directory.fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? SessionStorageError.alreadyExists : SessionStorageError.io
        }
        try file.verify(content: false, at: name)
        guard fsync(directory.fd) == 0 else { throw SessionStorageError.io }
        return directory.url.appendingPathComponent(name)
    }
    final class Lock {
        private let file: File
        init(_ directory: Directory, name: String) throws {
            if try info(directory, name) == nil { _ = try File(directory, name, create: true) }
            file = try File(directory, name)
            guard file.initial.st_mode & 0o777 == 0o600 else { throw SessionStorageError.unsafePath }
            guard flock(file.fd, LOCK_EX | LOCK_NB) == 0 else { throw SessionStorageError.busy }
            try file.verify()
        }
        func verify() throws { try file.verify() }
        deinit { _ = flock(file.fd, LOCK_UN) }
    }
}

/// Hold across the entire asynchronous paid-operation lifecycle, not just individual writes.
/// Each token owns one nonblocking flock descriptor; releasing the token releases the lock.
public final class SessionProcessingLock: @unchecked Sendable {
    private let lock: SessionIO.Lock
    fileprivate init(directory: SessionIO.Directory) throws {
        lock = try SessionIO.Lock(directory, name: ".processing.lock")
    }
    public func verify() throws { try lock.verify() }
}

/// Local-only namespaced output. Raw manifests/events/audio are never writable here.
/// Task revisions are append-only: interruption cannot erase the previous WAL phase.
/// Call from a worker queue; instances are intentionally not Sendable.
public final class SessionArtifactStore {
    private let directory: SessionIO.Directory
    private var runs: [String: SessionIO.Directory] = [:]
    private var taskIdentities: [String: stat] = [:]
    private static let finalNames: Set<String> = ["transcript.txt", "transcript.json", "summary.md", "minutes.md"]
    public init(sessionDirectory: URL) throws {
        guard SessionLibrary.validSessionName(sessionDirectory.lastPathComponent) else { throw SessionStorageError.unsafePath }
        directory = try SessionIO.directory(sessionDirectory)
    }
    public func acquireProcessingLock() throws -> SessionProcessingLock {
        try SessionProcessingLock(directory: directory)
    }
    public func createRun() throws -> String {
        let ai = try RecordingFolders.child(directory, name: "ai", existing: true)
        let name = "run-" + UUID().uuidString.lowercased()
        let handle = try RecordingFolders.child(ai, name: name, existing: false)
        _ = try SessionIO.atomic(handle, name: "run.json") { file in
            try SessionIO.write(file.fd, SessionIO.encode(["schemaVersion": 1, "runID": name,
                "createdUnixMS": Int64(Date().timeIntervalSince1970 * 1000)]))
        }
        runs[name] = handle
        guard fsync(ai.fd) == 0, fsync(directory.fd) == 0 else { throw SessionStorageError.io }
        return name
    }
    /// Newest first; reads only namespaced metadata, never starts/resumes a paid operation.
    public func listRuns() throws -> [String] {
        try directory.verify()
        guard try SessionIO.info(directory, "ai") != nil else { return [] }
        let ai = try SessionIO.child(directory, "ai")
        var entries: [(String, Int64)] = []
        for name in try SessionIO.names(ai, limit: 4096) where name.hasPrefix("run-") {
            let handle = try run(name)
            let object = try SessionIO.json(SessionIO.File(handle, "run.json").bounded(4096))
            guard object["schemaVersion"] as? Int == 1, object["runID"] as? String == name else { throw SessionStorageError.invalidMetadata }
            entries.append((name, try SessionLibrary.integer(object, "createdUnixMS")))
        }
        return entries.sorted { $0.1 == $1.1 ? $0.0 > $1.0 : $0.1 > $1.1 }.map { $0.0 }
    }
    public func latestRunID() throws -> String? { try listRuns().first }
    private func run(_ id: String) throws -> SessionIO.Directory {
        guard id.hasPrefix("run-"), UUID(uuidString: String(id.dropFirst(4)))?.uuidString.lowercased() == String(id.dropFirst(4)) else { throw SessionStorageError.invalidArtifact }
        try directory.verify()
        if let handle = runs[id] { try handle.verify(); return handle }
        let ai = try SessionIO.child(directory, "ai")
        let handle = try SessionIO.child(ai, id)
        runs[id] = handle
        return handle
    }
    private static func artifactLimit(_ name: String) throws -> Int {
        let intermediate = name.range(of: #"^(summary|minutes)-level[0-9]{1,2}-chunk[0-9]{1,5}\.md$"#, options: .regularExpression) != nil
        guard Self.finalNames.contains(name) || intermediate else { throw SessionStorageError.invalidArtifact }
        return name.hasPrefix("transcript.") ? 16 * 1024 * 1024 : 2 * 1024 * 1024
    }
    @discardableResult public func writeArtifact(runID: String, name: String, data: Data) throws -> URL {
        guard data.count <= (try Self.artifactLimit(name)) else { throw SessionStorageError.invalidArtifact }
        let handle = try run(runID), lock = try SessionIO.Lock(handle, name: ".write.lock")
        let receiptName = "artifact-" + name + ".json"
        guard try SessionIO.info(handle, receiptName) == nil else { throw SessionStorageError.alreadyExists }
        let url = try SessionIO.atomic(handle, name: name) { file in
            try lock.verify(); try SessionIO.write(file.fd, data)
        }
        let file = try SessionIO.File(handle, name)
        let hash = SessionAudioMerge.digest(data)
        guard try SessionAudioMerge.hash(file) == hash else { throw SessionStorageError.changedDuringRead }
        _ = try SessionIO.atomic(handle, name: receiptName) { output in
            try SessionIO.write(output.fd, SessionIO.encode(["schemaVersion": 1, "runID": runID, "name": name, "sha256": hash,
                "device": UInt64(file.initial.st_dev), "inode": UInt64(file.initial.st_ino)]))
        }
        try file.verify(); try lock.verify()
        return url
    }
    public func readArtifact(runID: String, name: String) throws -> Data? {
        let limit = try Self.artifactLimit(name)
        let handle = try run(runID), lock = try SessionIO.Lock(handle, name: ".write.lock")
        guard try SessionIO.info(handle, name + ".part") == nil else { throw SessionStorageError.invalidMetadata }
        guard try SessionIO.info(handle, name) != nil else { return nil }
        let file = try SessionIO.File(handle, name)
        let receiptFile = try SessionIO.File(handle, "artifact-" + name + ".json")
        let receipt = try SessionIO.json(receiptFile.bounded(4096)), data = try file.bounded(limit)
        guard receipt["schemaVersion"] as? Int == 1, receipt["runID"] as? String == runID, receipt["name"] as? String == name,
              receipt["sha256"] as? String == SessionAudioMerge.digest(data), file.initial.st_mode & 0o777 == 0o600,
              receipt["device"] as? UInt64 == UInt64(file.initial.st_dev), receipt["inode"] as? UInt64 == UInt64(file.initial.st_ino) else { throw SessionStorageError.invalidMetadata }
        try receiptFile.verify(); try lock.verify()
        return data
    }
    /// Publish only the four user-facing products at the fixed session root.
    /// Existing files require this run's durable receipt AND matching identity/content.
    @discardableResult public func publishArtifact(runID: String, name: String, data: Data) throws -> URL {
        guard Self.finalNames.contains(name), data.count <= (try Self.artifactLimit(name)) else { throw SessionStorageError.invalidArtifact }
        let handle = try run(runID), lock = try SessionIO.Lock(directory, name: ".publish.lock")
        let receiptName = "published-" + name + ".json"
        let hash = SessionAudioMerge.digest(data)
        if try SessionIO.info(directory, name) != nil {
            let file = try SessionIO.File(directory, name)
            let receiptFile = try SessionIO.File(handle, receiptName)
            let receipt = try SessionIO.json(receiptFile.bounded(4096))
            guard receipt["schemaVersion"] as? Int == 1, receipt["runID"] as? String == runID,
                  receipt["name"] as? String == name, receipt["sha256"] as? String == hash,
                  receipt["device"] as? UInt64 == UInt64(file.initial.st_dev), receipt["inode"] as? UInt64 == UInt64(file.initial.st_ino),
                  file.initial.st_mode & 0o777 == 0o600, try file.bounded(Self.artifactLimit(name)) == data else { throw SessionStorageError.alreadyExists }
            try receiptFile.verify(); try lock.verify()
            return directory.url.appendingPathComponent(name)
        }
        guard try SessionIO.info(handle, receiptName) == nil else { throw SessionStorageError.alreadyExists }
        let url = try SessionIO.atomic(directory, name: name) { file in
            try lock.verify(); try SessionIO.write(file.fd, data)
        }
        let file = try SessionIO.File(directory, name)
        guard try SessionAudioMerge.hash(file) == hash else { throw SessionStorageError.changedDuringRead }
        _ = try SessionIO.atomic(handle, name: receiptName) { output in
            try SessionIO.write(output.fd, SessionIO.encode(["schemaVersion": 1, "runID": runID, "name": name, "sha256": hash,
                "device": UInt64(file.initial.st_dev), "inode": UInt64(file.initial.st_ino)]))
        }
        try file.verify(); try lock.verify()
        return url
    }
    private static func validTask(_ task: [String: String]) -> Bool {
        let phases: Set<String> = ["created", "pending", "uploading", "uploaded", "submitting", "submitted", "transcribing", "transcribed", "summarizing", "complete", "completed", "failed", "cancelled", "submissionUncertain", "qwenUncertain"]
        let numeric: Set<String> = ["inputBytes", "inputDurationMS", "chunkCount", "qwenLevel", "qwenIndex", "updatedUnixMS"]
        guard let state = task["state"] ?? task["phase"], phases.contains(state), task["state"] == nil || task["phase"] == nil || task["state"] == task["phase"] else { return false }
        func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        for (key, value) in task {
            guard !value.isEmpty, value.utf8.count <= 1024 else { return false }
            if numeric.contains(key) { guard matches(value, #"^[0-9]{1,19}$"#), Int64(value) != nil else { return false }; continue }
            switch key {
            case "state", "phase": guard phases.contains(value) else { return false }
            case "provider": guard value == "dashscope" else { return false }
            case "model": guard ["paraformer-v2", "qwen-plus"].contains(value) else { return false }
            case "objectKey": guard matches(value, #"^[A-Za-z0-9_-][A-Za-z0-9_./-]{0,1023}$"#), !value.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
            case "taskID": guard matches(value, #"^[A-Za-z0-9_-]{1,128}$"#) else { return false }
            case "inputSHA256", "configurationSHA256": guard matches(value, #"^[a-fA-F0-9]{64}$"#) else { return false }
            case "docKind": guard ["summary", "minutes"].contains(value) else { return false }
            case "qwenInFlight": guard ["true", "false"].contains(value) else { return false }
            case "errorCode": guard matches(value, #"^[A-Za-z][A-Za-z0-9_]{0,63}$"#) else { return false }
            case "runID": guard value.hasPrefix("run-"), UUID(uuidString: String(value.dropFirst(4)))?.uuidString.lowercased() == String(value.dropFirst(4)) else { return false }
            default: return false
            }
        }
        return true
    }
    /// Restricted state only: never provider responses, credentials or capability URLs.
    @discardableResult public func writeTask(runID: String, task: [String: String]) throws -> URL {
        guard Self.validTask(task), task["runID"] == nil || task["runID"] == runID else { throw SessionStorageError.invalidArtifact }
        let handle = try run(runID), lock = try SessionIO.Lock(handle, name: ".write.lock")
        let revisions = try taskFiles(handle)
        // Read every earlier revision first: a partial/untrusted history is never overwritten or skipped.
        for (index, name) in revisions.enumerated() { _ = try taskObject(handle, name, revision: index) }
        let name = revisions.isEmpty ? "task.json" : String(format: "task-%08d.json", revisions.count)
        var object: [String: Any] = task; object["schemaVersion"] = 1; object["revision"] = revisions.count
        let url = try SessionIO.atomic(handle, name: name) { file in
            try lock.verify(); try SessionIO.write(file.fd, SessionIO.encode(object))
        }
        _ = try taskObject(handle, name, revision: revisions.count)
        return url
    }
    public func readTask(runID: String) throws -> [String: String]? {
        let handle = try run(runID), lock = try SessionIO.Lock(handle, name: ".write.lock")
        let files = try taskFiles(handle)
        var last: [String: String]?
        for (index, name) in files.enumerated() { last = try taskObject(handle, name, revision: index) }
        try lock.verify()
        return last
    }
    private func taskFiles(_ handle: SessionIO.Directory) throws -> [String] {
        let names = try SessionIO.names(handle, limit: 4096)
        guard !names.contains(where: { $0.hasPrefix("task") && $0.hasSuffix(".part") }) else { throw SessionStorageError.invalidMetadata }
        let files = names.filter { $0 == "task.json" || ($0.hasPrefix("task-") && $0.hasSuffix(".json")) }
        if files.isEmpty { return [] }
        guard files.contains("task.json") else { throw SessionStorageError.invalidMetadata }
        var ordered = ["task.json"]
        for index in 1..<files.count { ordered.append(String(format: "task-%08d.json", index)) }
        guard Set(ordered) == Set(files) else { throw SessionStorageError.invalidMetadata }
        return ordered
    }
    private func taskObject(_ handle: SessionIO.Directory, _ name: String, revision: Int) throws -> [String: String] {
        let file = try SessionIO.File(handle, name)
        let key = handle.url.path + "/" + name
        if let expected = taskIdentities[key], !SessionIO.same(expected, file.initial) { throw SessionStorageError.changedDuringRead }
        let object = try SessionIO.json(file.bounded(16384))
        guard object["schemaVersion"] as? Int == 1, object["revision"] as? Int == revision,
              file.initial.st_mode & 0o777 == 0o600 else { throw SessionStorageError.invalidMetadata }
        let task = object.reduce(into: [String: String]()) { result, pair in if let value = pair.value as? String { result[pair.key] = value } }
        guard Self.validTask(task), object.count == task.count + 2, task["runID"] == nil || task["runID"] == handle.url.lastPathComponent else { throw SessionStorageError.invalidMetadata }
        taskIdentities[key] = file.initial
        return task
    }
    public func setTitle(_ title: String) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512,
              !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw SessionStorageError.invalidArtifact }
        let metadata = try RecordingFolders.child(directory, name: "metadata", existing: true)
        let lock = try SessionIO.Lock(metadata, name: ".write.lock")
        let names = try SessionIO.names(metadata, limit: 4096).filter { $0.hasPrefix("title-") && $0.hasSuffix(".json") }
        let name = String(format: "title-%08d.json", names.count)
        _ = try SessionIO.atomic(metadata, name: name) { file in
            try lock.verify()
            try SessionIO.write(file.fd, SessionIO.encode(["schemaVersion": 1, "title": title]))
        }
        guard fsync(directory.fd) == 0 else { throw SessionStorageError.io }
    }
}
