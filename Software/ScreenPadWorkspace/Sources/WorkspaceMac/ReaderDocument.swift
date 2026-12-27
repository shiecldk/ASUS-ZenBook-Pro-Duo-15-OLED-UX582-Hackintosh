import Darwin
import Foundation
import WorkspaceCore

/// Read only the selected local file. The picker filter alone does not establish
/// that a path still names the same regular file when it is opened.
enum ReaderDocument {
    static let limit = 1_048_576

    static func read(_ selection: URL, validate: (URL) throws -> Void) throws -> String {
        guard selection.isFileURL, selection.baseURL == nil,
            selection.host == nil || selection.host == "" || selection.host == "localhost",
            selection.user == nil, selection.password == nil, selection.port == nil,
            selection.query == nil, selection.fragment == nil,
            selection.path.hasPrefix("/"), !selection.path.hasPrefix("//"),
            !selection.absoluteString.contains("%00")
        else { throw WorkspaceFailure.denied }
        let url = URL(fileURLWithPath: selection.path, isDirectory: false)
        return try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw WorkspaceFailure.denied }
            var original = stat()
            guard lstat(path, &original) == 0,
                original.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                original.st_flags & UInt32(SF_DATALESS) == 0,
                (1...off_t(limit)).contains(original.st_size)
            else { throw WorkspaceFailure.unsupported }
            try validate(url)
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
            guard fd >= 0 else { throw WorkspaceFailure.denied }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var current = stat()
            guard fstat(fd, &current) == 0, matches(original, current) else { throw WorkspaceFailure.stale }
            let text = try decode(count: Int(original.st_size)) { try file.read(upToCount: $0) }
            guard fstat(fd, &current) == 0, matches(original, current),
                lstat(path, &current) == 0, matches(original, current)
            else { throw WorkspaceFailure.stale }
            return text
        }
    }

    private static func matches(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode
            && a.st_size == b.st_size && a.st_flags == b.st_flags
            && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
            && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    /// Require the entire advertised length and EOF, including on a short read.
    static func decode(count: Int, next: (Int) throws -> Data?) throws -> String {
        guard (1...limit).contains(count) else { throw WorkspaceFailure.unsupported }
        var bytes = Data(capacity: count)
        while bytes.count < count {
            let request = min(65_536, count - bytes.count)
            guard let part = try next(request), !part.isEmpty, part.count <= request else {
                throw WorkspaceFailure.stale
            }
            bytes.append(part)
        }
        guard try next(1)?.isEmpty != false else { throw WorkspaceFailure.stale }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard !bytes.isEmpty, !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
            throw WorkspaceFailure.unsupported
        }
        return text
    }
}
