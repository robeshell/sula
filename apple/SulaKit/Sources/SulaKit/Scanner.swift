import Foundation

/// Reads a directory tree into a `DirNode` snapshot. Read-only: one bulk listing per
/// directory, names and sizes only, no file contents.
public enum Scanner {
    public enum ScanError: Error, LocalizedError {
        case notFound(String)

        public var errorDescription: String? {
            switch self {
            case .notFound(let path): "找不到或无法读取：\(path)"
            }
        }
    }

    public static let maxDepth = 8

    /// Scans a folder. A single file is treated as that file plus the files sharing its
    /// name in the same folder (subtitles, NFO), without listing the rest of the folder's units.
    public static func scan(_ url: URL) throws -> DirNode {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ScanError.notFound(url.path)
        }
        if isDirectory.boolValue {
            return try scanDirectory(url, depth: 0)
        }
        let parent = url.deletingLastPathComponent()
        let stem = PathUtil.splitExtension(url.lastPathComponent).stem
        var node = try scanDirectory(parent, depth: maxDepth)
        node.files = node.files.filter { $0.name == url.lastPathComponent || $0.name.hasPrefix(stem + ".") }
        node.dirs = []
        return node
    }

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

    private static func scanDirectory(_ url: URL, depth: Int) throws -> DirNode {
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch {
            // The picked folder must be readable; an unreadable subfolder is just skipped.
            if depth == 0 { throw ScanError.notFound(url.path) }
            return DirNode(path: url.path)
        }

        var node = DirNode(path: url.path)
        for child in children {
            let values = try? child.resourceValues(forKeys: Set(keys))
            // Symbolic links are not followed: their target may belong to another folder.
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                if depth < maxDepth {
                    node.dirs.append(try scanDirectory(child, depth: depth + 1))
                }
            } else {
                node.files.append(FileEntry(name: child.lastPathComponent, size: Int64(values?.fileSize ?? 0)))
            }
        }
        node.files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        node.dirs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return node
    }

    /// Folders that hold other things besides one title (home, Downloads, a volume root).
    /// Picking one of these never renames the folder itself.
    public static func isSharedLocation(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        let shared = ["", "Downloads", "Desktop", "Documents", "Movies"].map {
            $0.isEmpty ? home : PathUtil.join(home, $0)
        }
        if path == "/" || shared.contains(path) { return true }
        let parts = path.split(separator: "/")
        // `/Volumes/Share` is the mount itself.
        return parts.first == "Volumes" && parts.count <= 2
    }
}
