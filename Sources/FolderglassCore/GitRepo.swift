import Compression
import CryptoKit
import Foundation

public struct GitCommit: Sendable, Equatable {
    public let hash: String
    public let subject: String
    public let author: String
    public let date: Date?
}

public struct GitStatus: Sendable, Equatable {
    public let modified: Int
    public let deleted: Int
    public let staged: Bool
    public let untracked: Int?

    public init(modified: Int, deleted: Int, staged: Bool = false, untracked: Int? = 0) {
        self.modified = modified
        self.deleted = deleted
        self.staged = staged
        self.untracked = untracked
    }

    public var isClean: Bool { modified == 0 && deleted == 0 && !staged && untracked == 0 }
}

public struct GitInfo: Sendable {
    public let branch: String?
    public let head: String?
    public let lastCommit: GitCommit?
    public let status: GitStatus?
    public let remote: String?
}

public enum GitReader {
    public static func read(_ root: URL, statusBudget: TimeInterval = 3) -> GitInfo? {
        guard !FolderScanner.isDataless(root), let gitDir = gitDirectory(for: root), !FolderScanner.isDataless(gitDir) else { return nil }
        let commonDir = commonDirectory(for: gitDir)
        guard !FolderScanner.isDataless(commonDir),
              !FolderScanner.isDataless(gitDir.appending(path: "HEAD")),
              !FolderScanner.isDataless(gitDir.appending(path: "index")) else { return nil }
        let headRef = text(gitDir.appending(path: "HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines)
        var branch: String?
        var head: String?
        if let headRef, headRef.hasPrefix("ref: ") {
            let ref = String(headRef.dropFirst(5))
            branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref
            head = resolve(ref, in: commonDir)
        } else if let headRef, headRef.count == 40 {
            head = headRef
        }
        let commit = head.flatMap { commitInfo($0, in: commonDir) } ?? reflogCommit(gitDir, head: head)
        return GitInfo(
            branch: branch,
            head: head,
            lastCommit: commit,
            status: status(root: root, gitDir: gitDir, commonDir: commonDir, headTree: head.map { headTree($0, in: commonDir) } ?? unbornTree(commonDir), budget: statusBudget),
            remote: remote(in: commonDir)
        )
    }

    static func gitDirectory(for root: URL) -> URL? {
        let dotGit = root.appending(path: ".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return dotGit }
        guard let pointer = text(dotGit)?.trimmingCharacters(in: .whitespacesAndNewlines), pointer.hasPrefix("gitdir: ") else { return nil }
        let path = String(pointer.dropFirst(8))
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path).standardizedFileURL
    }

    static func commonDirectory(for gitDir: URL) -> URL {
        guard let common = text(gitDir.appending(path: "commondir"))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return gitDir }
        return common.hasPrefix("/") ? URL(fileURLWithPath: common) : gitDir.appending(path: common).standardizedFileURL
    }

    static func resolve(_ ref: String, in commonDir: URL) -> String? {
        if let loose = text(commonDir.appending(path: ref))?.trimmingCharacters(in: .whitespacesAndNewlines), loose.count == 40 {
            return loose
        }
        guard let packed = text(commonDir.appending(path: "packed-refs")) else { return nil }
        for line in packed.split(separator: "\n") where line.hasSuffix(" " + ref) {
            return String(line.prefix(40))
        }
        return nil
    }

    static func remote(in commonDir: URL) -> String? {
        guard let config = text(commonDir.appending(path: "config")) else { return nil }
        var inOrigin = false
        for raw in config.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inOrigin = line == "[remote \"origin\"]"; continue }
            guard inOrigin, line.hasPrefix("url") else { continue }
            guard let value = line.split(separator: "=", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) else { continue }
            return displayRemote(value)
        }
        return nil
    }

    public static func displayRemote(_ url: String) -> String {
        var value = url
        if value.hasSuffix(".git") { value.removeLast(4) }
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        if let at = value.firstIndex(of: "@"), !value[..<at].contains("/") { value = String(value[value.index(after: at)...]) }
        if let colon = value.firstIndex(of: ":"), !value[..<colon].contains("/") {
            value.replaceSubrange(colon...colon, with: "/")
        }
        return value
    }

    static func commitInfo(_ hash: String, in commonDir: URL) -> GitCommit? {
        guard let body = object(hash, in: commonDir), let content = String(data: body, encoding: .utf8) else { return nil }
        let parts = content.components(separatedBy: "\n\n")
        guard let header = parts.first else { return nil }
        var author = ""
        var date: Date?
        for line in header.split(separator: "\n") where line.hasPrefix("author ") {
            let fields = line.dropFirst(7)
            if let open = fields.firstIndex(of: "<") {
                author = fields[..<open].trimmingCharacters(in: .whitespaces)
            }
            let tail = fields.split(separator: " ")
            if tail.count >= 2, let seconds = TimeInterval(tail[tail.count - 2]) { date = Date(timeIntervalSince1970: seconds) }
        }
        let message = parts.dropFirst().joined(separator: "\n\n")
        let subject = message.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return GitCommit(hash: hash, subject: subject, author: author, date: date)
    }

    static func unbornTree(_ commonDir: URL) -> Data? {
        FileManager.default.fileExists(atPath: commonDir.appending(path: "reftable").path) ? nil : treeHash([], prefix: 0)
    }

    static func headTree(_ commit: String, in commonDir: URL) -> Data? {
        guard let body = object(commit, in: commonDir),
              let line = String(data: body.prefix(46), encoding: .utf8), line.hasPrefix("tree ") else { return nil }
        return Data(hex: String(line.dropFirst(5).prefix(40)))
    }

    static func reflogCommit(_ gitDir: URL, head: String?) -> GitCommit? {
        guard let log = text(gitDir.appending(path: "logs/HEAD")),
              let line = log.split(separator: "\n").last,
              let tab = line.firstIndex(of: "\t") else { return nil }
        let meta = line[..<tab].split(separator: " ")
        guard meta.count >= 4 else { return nil }
        let message = String(line[line.index(after: tab)...])
        let subject = message.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? message
        let nameEnd = max(2, meta.firstIndex { $0.hasPrefix("<") } ?? 2)
        return GitCommit(
            hash: head ?? String(meta[1]),
            subject: subject,
            author: meta[2..<nameEnd].joined(separator: " "),
            date: TimeInterval(meta[meta.count - 2]).map { Date(timeIntervalSince1970: $0) }
        )
    }

    static func object(_ hash: String, in commonDir: URL) -> Data? {
        let objects = commonDir.appending(path: "objects")
        let loose = objects.appending(path: String(hash.prefix(2))).appending(path: String(hash.dropFirst(2)))
        guard !FolderScanner.isDataless(objects) else { return nil }
        if !FolderScanner.isDataless(loose), let compressed = try? Data(contentsOf: loose), let raw = inflate(compressed, capacity: 1 << 20),
           let nul = raw.firstIndex(of: 0), raw.prefix(upTo: nul).starts(with: Data("commit".utf8)) {
            return raw.suffix(from: nul + 1)
        }
        let pack = objects.appending(path: "pack")
        guard let sha = Data(hex: hash), !FolderScanner.isDataless(pack),
              let packs = try? FileManager.default.contentsOfDirectory(at: pack, includingPropertiesForKeys: nil) else { return nil }
        for idx in packs where idx.pathExtension == "idx" {
            guard let offset = packOffset(of: sha, idx: idx) else { continue }
            return packedCommit(at: offset, pack: idx.deletingPathExtension().appendingPathExtension("pack"))
        }
        return nil
    }

    static func packOffset(of sha: Data, idx: URL) -> UInt64? {
        guard !FolderScanner.isDataless(idx), let data = try? Data(contentsOf: idx, options: .alwaysMapped), data.count > 1032,
              data.prefix(4) == Data([0xFF, 0x74, 0x4F, 0x63]), data.uint32(at: 4) == 2 else { return nil }
        let first = Int(sha[sha.startIndex])
        let total = Int(data.uint32(at: 8 + 255 * 4))
        var low = first == 0 ? 0 : Int(data.uint32(at: 8 + (first - 1) * 4))
        var high = Int(data.uint32(at: 8 + first * 4))
        let names = 8 + 256 * 4
        guard high <= total, low <= high, data.count >= names + total * 28 else { return nil }
        while low < high {
            let mid = (low + high) / 2
            let start = names + mid * 20
            let candidate = data.subdata(in: start..<start + 20)
            if candidate == sha {
                let offsets = names + total * 24
                let small = data.uint32(at: offsets + mid * 4)
                guard small & 0x8000_0000 != 0 else { return UInt64(small) }
                let large = offsets + total * 4 + Int(small & 0x7FFF_FFFF) * 8
                guard large + 8 <= data.count else { return nil }
                return UInt64(data.uint32(at: large)) << 32 | UInt64(data.uint32(at: large + 4))
            }
            if candidate.lexicographicallyPrecedes(sha) { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    static func packedCommit(at offset: UInt64, pack: URL) -> Data? {
        guard !FolderScanner.isDataless(pack), let data = try? Data(contentsOf: pack, options: .alwaysMapped), offset < data.count else { return nil }
        var position = data.startIndex + Int(offset)
        var byte = data[position]
        guard (byte >> 4) & 0x7 == 1 else { return nil }
        var size = Int(byte & 0x0F)
        var shift = 4
        while byte & 0x80 != 0 {
            position += 1
            guard position < data.endIndex, shift <= 28 else { return nil }
            byte = data[position]
            size |= Int(byte & 0x7F) << shift
            shift += 7
        }
        position += 1
        guard size <= 16 << 20, position < data.endIndex else { return nil }
        let end = min(data.endIndex, position + size + 4096)
        return inflate(data.subdata(in: position..<end), capacity: size)
    }

    static func inflate(_ zlib: Data, capacity: Int) -> Data? {
        guard zlib.count > 2, capacity > 0 else { return nil }
        let deflated = zlib.dropFirst(2)
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { out in
            deflated.withUnsafeBytes { input in
                compression_decode_buffer(
                    out.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    input.bindMemory(to: UInt8.self).baseAddress!, deflated.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        return written > 0 ? output.prefix(written) : nil
    }

    struct IndexEntry {
        let path: [UInt8]
        let mode: UInt32
        let sha: Data
    }

    static func status(root: URL, gitDir: URL, commonDir: URL, headTree: Data?, budget: TimeInterval) -> GitStatus? {
        let deadline = Date().addingTimeInterval(budget)
        if headTree == treeHash([], prefix: 0), !FileManager.default.fileExists(atPath: gitDir.appending(path: "index").path) {
            let count = try? untracked(root: root, commonDir: commonDir, tracked: [], deadline: deadline)
            return GitStatus(modified: 0, deleted: 0, untracked: count)
        }
        guard let index = try? Data(contentsOf: gitDir.appending(path: "index"), options: .alwaysMapped),
              index.count >= 12, index.prefix(4) == Data("DIRC".utf8) else { return nil }
        let version = index.uint32(at: 4)
        guard (2...4).contains(version) else { return nil }
        let count = Int(index.uint32(at: 8))
        var tracked = Set<String>()
        var position = 12
        var modified = 0
        var deleted = 0
        var previousPath = [UInt8]()
        var entries = [IndexEntry]()
        var unmerged = false

        for _ in 0..<count {
            guard position + 62 <= index.count else { return nil }
            if Task.isCancelled || Date() >= deadline { return nil }
            let mtime = index.uint32(at: position + 8)
            let mtimeNanos = index.uint32(at: position + 12)
            let mode = index.uint32(at: position + 24)
            let size = index.uint32(at: position + 36)
            let sha = index.subdata(in: index.startIndex + position + 40..<index.startIndex + position + 60)
            let flags = UInt16(index[index.startIndex + position + 60]) << 8 | UInt16(index[index.startIndex + position + 61])
            let extended = version >= 3 && flags & 0x4000 != 0
            guard position + (extended ? 64 : 62) <= index.count else { return nil }
            let extraFlags: UInt16 = extended
                ? UInt16(index[index.startIndex + position + 62]) << 8 | UInt16(index[index.startIndex + position + 63])
                : 0
            var nameStart = position + (extended ? 64 : 62)
            var strip = previousPath.count
            if version == 4 {
                guard let prefix = varint(index, at: nameStart), prefix.value <= previousPath.count else { return nil }
                (strip, nameStart) = prefix
            }
            guard let nul = index[(index.startIndex + nameStart)...].firstIndex(of: 0) else { return nil }
            let pathBytes = Array(previousPath.dropLast(strip)) + index[(index.startIndex + nameStart)..<nul]
            previousPath = pathBytes
            let path = String(decoding: pathBytes, as: UTF8.self)
            if version == 4 {
                position = nul - index.startIndex + 1
            } else {
                position += ((nameStart - position) + pathBytes.count + 8) & ~7
            }

            tracked.insert(path)
            let stage = (flags >> 12) & 0x3
            if stage != 0 {
                unmerged = true
            } else if extraFlags & 0x2000 == 0 {
                entries.append(IndexEntry(path: pathBytes, mode: mode, sha: sha))
            }
            let skip = stage != 0 || flags & 0x8000 != 0 || extraFlags & 0x4000 != 0 || mode & 0o170000 == 0o160000
            if skip { continue }

            var info = stat()
            guard lstat(root.appending(path: path).path, &info) == 0 else {
                deleted += 1
                continue
            }
            if info.st_flags & UInt32(SF_DATALESS) != 0 { return nil }
            if UInt32(truncatingIfNeeded: info.st_size) != size {
                modified += 1
            } else if UInt32(truncatingIfNeeded: info.st_mtimespec.tv_sec) != mtime
                        || (mtimeNanos != 0 && UInt32(truncatingIfNeeded: info.st_mtimespec.tv_nsec) != mtimeNanos) {
                if mode & 0o170000 == 0o120000 {
                    modified += 1
                } else if let hash = blobHash(root.appending(path: path), size: Int(size)), hash != sha {
                    modified += 1
                }
            }
        }
        let staged = unmerged || headTree.map { treeHash(entries[...], prefix: 0) != $0 } ?? false
        let newFiles = try? untracked(root: root, commonDir: commonDir, tracked: tracked, deadline: deadline)
        return GitStatus(modified: modified, deleted: deleted, staged: staged, untracked: newFiles)
    }

    static func treeHash(_ entries: ArraySlice<IndexEntry>, prefix: Int) -> Data {
        var body = Data()
        var rest = entries
        while let first = rest.first {
            let name = first.path[prefix...]
            let isSparseDirectory = first.mode & 0o170000 == 0o040000
            if !isSparseDirectory, let slash = name.firstIndex(of: UInt8(ascii: "/")) {
                let directory = first.path[...slash]
                let end = rest.firstIndex { !$0.path.starts(with: directory) } ?? rest.endIndex
                body += Data("40000 ".utf8) + name[..<slash] + [0] + treeHash(rest[..<end], prefix: slash + 1)
                rest = rest[end...]
            } else {
                let entryName = isSparseDirectory && name.last == UInt8(ascii: "/") ? name.dropLast() : name
                body += Data("\(String(first.mode, radix: 8)) ".utf8) + entryName + [0] + first.sha
                rest = rest.dropFirst()
            }
        }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("tree \(body.count)\0".utf8))
        hasher.update(data: body)
        return Data(hasher.finalize())
    }

    static func varint(_ data: Data, at offset: Int) -> (value: Int, end: Int)? {
        var position = offset
        guard position < data.count else { return nil }
        var byte = data[data.startIndex + position]
        var value = Int(byte & 0x7F)
        while byte & 0x80 != 0 {
            position += 1
            guard position < data.count, value < Int.max >> 8 else { return nil }
            byte = data[data.startIndex + position]
            value = (value + 1) << 7 | Int(byte & 0x7F)
        }
        return (value, position + 1)
    }

    static func blobHash(_ file: URL, size: Int) -> Data? {
        guard size <= 16 << 20, !FolderScanner.isDataless(file), let content = try? Data(contentsOf: file) else { return nil }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(content.count)\0".utf8))
        hasher.update(data: content)
        return Data(hasher.finalize())
    }

    static func text(_ url: URL) -> String? {
        guard !FolderScanner.isDataless(url) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    func uint32(at offset: Int) -> UInt32 {
        let start = startIndex + offset
        return self[start..<start + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
