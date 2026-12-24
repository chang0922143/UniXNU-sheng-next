import Foundation

/// 共享目录内的相对路径校验：拒绝绝对路径、`..`、反斜杠、NUL，并把符号链接解析后限制在共享根目录内。
enum SharedPath {
    static func normalize(_ raw: String) -> String? {
        if raw.contains("\0") || raw.contains("\\") { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var clean: [String] = []
        for part in parts {
            if part == "." { continue }
            if part == ".." { return nil }
            clean.append(part)
        }
        return clean.joined(separator: "/")
    }

    static func resolve(root: URL, relative: String) -> URL? {
        guard let normalized = normalize(relative) else { return nil }
        let fm = FileManager.default
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = normalized.isEmpty
            ? base
            : base.appendingPathComponent(normalized).standardizedFileURL
        let resolved = fm.fileExists(atPath: candidate.path) ? candidate.resolvingSymlinksInPath() : candidate
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard resolved.path == base.path || resolved.path.hasPrefix(basePath) else { return nil }
        return resolved
    }

    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return name.utf8.count <= 255
    }

    static func join(_ directory: String, _ name: String) -> String {
        let base = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.isEmpty { return name }
        return base + "/" + name
    }

    static func parent(of relative: String) -> String {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: "/")
    }
}