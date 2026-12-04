import Foundation
import Darwin

/// Pure path selection is safe at launch. Only prepareRoot performs filesystem I/O;
/// call it after the user chooses to record, off the main thread.
public enum RecordingFolders {
    public static func defaultRoot(documents: URL) -> URL {
        documents.appendingPathComponent("小豹录音棒", isDirectory: true)
    }

    /// The recording captures its calendar/time zone once, not the wall clock of a write.
    public static func dayURL(root: URL, date: Date, calendar: Calendar) -> URL {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return root.appendingPathComponent(String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), isDirectory: true)
    }

    /// UI/open-folder destination follows the last written codec frame, even while
    /// a new day's WAV is still .part and no sealed URL has been published yet.
    public static func dayURL(root:URL,captureStartDate:Date,pcmBytes:Int64,calendar:Calendar)->URL {
        let frame=pcmBytes>0 ? (pcmBytes-1)/640 : 0
        return dayURL(root:root,date:captureStartDate.addingTimeInterval(Double(frame)/50.0),calendar:calendar)
    }

    public static func prepareRoot(root: URL) throws {
        guard root.isFileURL, root.path != "/" else { throw ContinuousArchive.Error.unsafePath }
        let url = root.standardizedFileURL
        let parent = try openDirectory(url.deletingLastPathComponent())
        _ = try child(parent, name: url.lastPathComponent, existing: true, privateMode: false)
    }

    /// Handles form only the currently live ancestry, never a history of days.
    final class DirectoryHandle {
        let url: URL
        let fd: Int32
        let device: dev_t
        let inode: ino_t
        let parent: DirectoryHandle?
        init(url: URL, fd: Int32, info: stat, parent: DirectoryHandle? = nil) {
            self.url = url; self.fd = fd; device = info.st_dev; inode = info.st_ino; self.parent = parent
        }
        deinit { Darwin.close(fd) }
        func verify() throws {
            try parent?.verify()
            var path = stat(), handle = stat()
            guard lstat(url.path, &path) == 0, fstat(fd, &handle) == 0,
                  path.st_mode & S_IFMT == S_IFDIR,
                  path.st_dev == device, path.st_ino == inode,
                  handle.st_dev == device, handle.st_ino == inode else { throw ContinuousArchive.Error.unsafePath }
        }
    }

    /// Walk descriptors rather than resolving links. No user-controlled ancestor is followed.
    static func openDirectory(_ url: URL) throws -> DirectoryHandle {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw ContinuousArchive.Error.unsafePath }
        let absolute = url.standardizedFileURL
        var fd = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ContinuousArchive.Error.unsafePath }
        // Foundation deliberately preserves macOS's sealed system aliases in
        // resolvingSymlinksInPath. Expand only these fixed, root-owned aliases;
        // never resolve an application/user-controlled link.
        var components = Array(absolute.pathComponents.dropFirst())
        if let first = components.first, ["var", "tmp", "etc"].contains(first) {
            var info = stat()
            let alias = "/" + first
            if lstat(alias, &info) == 0, info.st_mode & S_IFMT == S_IFLNK, info.st_uid == 0 {
                let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: alias)
                guard destination == "private/" + first || destination == "/private/" + first else {
                    Darwin.close(fd); throw ContinuousArchive.Error.unsafePath
                }
                components.insert("private", at: 0)
            }
        }
        for component in components {
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            Darwin.close(fd)
            guard next >= 0 else { throw ContinuousArchive.Error.unsafePath }
            fd = next
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else { Darwin.close(fd); throw ContinuousArchive.Error.io }
        return DirectoryHandle(url: absolute, fd: fd, info: info)
    }

    static func child(_ parent: DirectoryHandle, name: String, existing: Bool, privateMode: Bool = true) throws -> DirectoryHandle {
        try parent.verify()
        let created = mkdirat(parent.fd, name, 0o700) == 0
        if !created { guard existing && errno == EEXIST else { throw ContinuousArchive.Error.io } }
        let fd = openat(parent.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ContinuousArchive.Error.unsafePath }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o022 == 0,
              (!privateMode || created || info.st_mode & 0o777 == 0o700),
              (!created || fchmod(fd, 0o700) == 0) else {
            Darwin.close(fd); throw ContinuousArchive.Error.unsafePath
        }
        let result = DirectoryHandle(url: parent.url.appendingPathComponent(name, isDirectory: true), fd: fd, info: info, parent: parent)
        try result.verify()
        return result
    }
}
