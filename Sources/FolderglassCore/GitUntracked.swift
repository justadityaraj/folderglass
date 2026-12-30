import Foundation

extension GitReader {
    static func untracked(root: URL, commonDir: URL, tracked: Set<String>, deadline: Date) throws -> Int? {
        func readRules(_ url: URL) throws -> String {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { return "" }
                throw CocoaError(.fileReadUnknown)
            }
            guard info.st_mode & S_IFMT == S_IFREG else { return "" }
            guard info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size <= 1 << 20 else { throw CocoaError(.fileReadUnknown) }
            return try String(contentsOf: url, encoding: .utf8)
        }

        guard Date() < deadline else { return nil }
        let home = FolderScanner.homeDirectory
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        var excludes = config + "/git/ignore"
        var ignoreCase = false
        for url in [URL(fileURLWithPath: config + "/git/config"), URL(fileURLWithPath: home + "/.gitconfig"), commonDir.appending(path: "config")] {
            var core = false
            for line in try readRules(url).split(whereSeparator: \.isNewline) {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("[") { core = text.lowercased() == "[core]"; continue }
                guard core else { continue }
                let pair = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard pair.count == 2 else { continue }
                switch pair[0].lowercased() {
                case "excludesfile": excludes = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                case "ignorecase": ignoreCase = ["true", "yes", "on", "1"].contains(pair[1].lowercased())
                default: break
                }
            }
        }
        if excludes.hasPrefix("~/") { excludes = home + excludes.dropFirst() }
        let global = excludes.hasPrefix("/") ? URL(fileURLWithPath: excludes) : root.appending(path: excludes)
        let base = try readRules(global) + "\n" + readRules(commonDir.appending(path: "info/exclude"))
        let paths = ignoreCase ? Set(tracked.lazy.map { $0.lowercased() }) : tracked
        var scopes = [("", GitIgnore(base, ignoreCase: ignoreCase))]
        var count = 0
        var failed = false
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [], errorHandler: { _, _ in
            failed = true
            return false
        }) else { return nil }

        func enter(_ url: URL, prefix: String) throws {
            let contents = try readRules(url.appending(path: ".gitignore"))
            scopes.append((prefix, GitIgnore(contents, ignoreCase: ignoreCase)))
        }
        try enter(root, prefix: "")
        while let url = walker.nextObject() as? URL {
            guard !Task.isCancelled, Date() < deadline else { return nil }
            while scopes.count > walker.level + 1 { scopes.removeLast() }
            let name = url.lastPathComponent
            let path = scopes.last!.0 + name
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            if name.lowercased() == ".git" || paths.contains(ignoreCase ? path.lowercased() : path) {
                if directory { walker.skipDescendants() }
                continue
            }
            let ignored = scopes.reversed().lazy.compactMap { prefix, rules in
                rules.ignored(String(path.dropFirst(prefix.count)), isDirectory: directory)
            }.first ?? false
            if ignored {
                if directory { walker.skipDescendants() }
            } else if directory {
                guard info.st_flags & UInt32(SF_DATALESS) == 0, !FolderScanner.skippedFolders.contains(url.path) else { return nil }
                if FileManager.default.fileExists(atPath: url.appending(path: ".git").path) {
                    walker.skipDescendants()
                    count += 1
                } else {
                    try enter(url, prefix: path + "/")
                }
            } else {
                count += 1
            }
        }
        return failed || Date() >= deadline ? nil : count
    }
}
