import Darwin
import Foundation
import UniformTypeIdentifiers
import WorkspaceCore

/// A path can be reused after the picker or confirmation closes. Keep the
/// identity of the local object in memory for the lifetime of the link.
struct GroupFile: Equatable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t

    @MainActor
    init(_ url: URL, document: UTType? = nil) throws {
        guard let path = MacWindowPort.localPath(url) else { throw WorkspaceFailure.denied }
        let fresh = URL(fileURLWithPath: path, isDirectory: document == nil)
        var info = stat()
        let kind = document == nil ? mode_t(S_IFDIR) : mode_t(S_IFREG)
        guard lstat(path, &info) == 0, info.st_mode & mode_t(S_IFMT) == kind,
            info.st_flags & UInt32(SF_DATALESS) == 0
        else { throw WorkspaceFailure.unsupported }
        let values = try fresh.resourceValues(forKeys: [
            .canonicalPathKey, .volumeIsLocalKey, .isAliasFileKey, .isUbiquitousItemKey, .isReadableKey,
        ])
        guard values.volumeIsLocal == true, values.isAliasFile == false, values.isUbiquitousItem != true,
            values.isReadable == true, let real = values.canonicalPath
        else { throw WorkspaceFailure.unsupported }
        if let document { try LocalDocument.validate(fresh, type: document) }
        // A bookmark resolves to the real path, also for a file chosen through a linked folder.
        self.url = URL(fileURLWithPath: real, isDirectory: document == nil)
        device = info.st_dev
        inode = info.st_ino
    }
}

@MainActor
final class GroupBookmark {
    struct Unavailable: Error {}

    private let data: Data
    private let file: GroupFile
    private let type: UTType

    init(_ url: URL, type: UTType) throws {
        self.type = type
        file = try GroupFile(url, document: type)
        data = try file.url.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        guard data.count <= 32_768 else { throw WorkspaceFailure.capacity }
        _ = try resolve()
    }

    func resolve() throws -> URL {
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale),
            !stale, (try? GroupFile(url, document: type)) == file
        else { throw Unavailable() }
        return file.url
    }

    // Undo cannot keep a document or its path alive after Unlink.
    func check() -> MacWindowPort.DocumentCheck {
        { [weak self] in try? self?.resolve() }
    }
}
