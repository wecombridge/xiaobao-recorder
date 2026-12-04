import Foundation
import Darwin

/// A pre-created, exclusive 0600 report in an owned 0700 local temporary root.
/// Background-only filesystem work; descriptor/inode validation defeats path replacement.
public final class AudioProbeOutput: @unchecked Sendable {
    /// Hard cap for bounded allowlisted metadata, not audio or transport/ACK limits.
    public static let maximumReportBytes = 1_048_576

    private let directory: Int32
    private let file: Int32
    private let name: String
    private let device: dev_t
    private let inode: ino_t
    private let lock = NSLock()
    private var commitStarted = false

    private init(directory: Int32, file: Int32, name: String, stat: Darwin.stat) {
        self.directory = directory
        self.file = file
        self.name = name
        device = stat.st_dev
        inode = stat.st_ino
    }

    public enum Failure: Error { case unsafePath, io }

    public static func prepare(_ request: AudioProbeRequest) throws -> AudioProbeOutput {
        let folder = URL(fileURLWithPath: request.folderPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let report = URL(fileURLWithPath: request.reportPath).standardizedFileURL
        let roots = [URL(fileURLWithPath: "/private/tmp", isDirectory: true), FileManager.default.temporaryDirectory]
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path + "/" }
        guard roots.contains(where: { folder.path.hasPrefix($0) }),
              report.deletingLastPathComponent().resolvingSymlinksInPath() == folder else { throw Failure.unsafePath }
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey])
        guard values.isDirectory == true, values.volumeIsLocal == true else { throw Failure.unsafePath }
        let dir = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Failure.unsafePath }
        var ds = Darwin.stat()
        guard fstat(dir, &ds) == 0, ds.st_uid == geteuid(), ds.st_mode & 0o777 == 0o700 else {
            close(dir); throw Failure.unsafePath
        }
        let name = report.lastPathComponent
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { close(dir); throw Failure.unsafePath }
        var fs = Darwin.stat()
        guard fstat(fd, &fs) == 0, fs.st_uid == geteuid(), fs.st_nlink == 1, fs.st_mode & 0o777 == 0o600 else {
            close(fd); close(dir); throw Failure.unsafePath
        }
        return AudioProbeOutput(directory: dir, file: fd, name: name, stat: fs)
    }

    /// Single-use and serialized through validation, writes and both fsync calls.
    /// Oversize rejection happens before any write and does not consume the commit.
    public func commit(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard data.count <= Self.maximumReportBytes else { throw Failure.io }
        guard !commitStarted else { throw Failure.unsafePath }
        var fs = Darwin.stat(), named = Darwin.stat()
        guard fstat(file, &fs) == 0, fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              fs.st_dev == device, fs.st_ino == inode, named.st_dev == device, named.st_ino == inode,
              fs.st_nlink == 1, fs.st_size == 0, fs.st_mode & 0o777 == 0o600 else { throw Failure.unsafePath }
        // Also seals empty successful commits and partial I/O failures against reuse.
        commitStarted = true
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw Failure.io }
                offset += n
            }
        }
        guard fsync(file) == 0, fsync(directory) == 0 else { throw Failure.io }
    }

    deinit { close(file); close(directory) }
}
