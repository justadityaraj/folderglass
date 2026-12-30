import Foundation

public struct GitIgnore {
    private struct Rule {
        let pattern: String
        let negated: Bool
        let directoryOnly: Bool
        let anchored: Bool
        let components: [String]?

        init?(_ line: Substring) {
            var text = line
            while text.last == " " && text.dropLast().reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) {
                text = text.dropLast()
            }
            guard !text.isEmpty, text.first != "#" else { return nil }
            negated = text.first == "!"
            if negated { text = text.dropFirst() }
            directoryOnly = text.last == "/"
            if directoryOnly { text = text.dropLast() }
            anchored = text.contains("/")
            if text.first == "/" { text = text.dropFirst() }
            guard !text.isEmpty else { return nil }
            pattern = String(text)
            components = anchored && text.contains("**") ? text.split(separator: "/").map(String.init) : nil
        }

        func matches(_ path: String, name: String, flags: Int32) -> Bool {
            guard let components else { return fnmatch(pattern, anchored ? path : name, flags) == 0 }
            let parts = path.split(separator: "/").map(String.init)
            var i = 0, j = 0
            var star: Int?, retry = 0
            while i < parts.count {
                if j < components.count, components[j] == "**" {
                    if j == components.count - 1 { return true }
                    star = j
                    retry = i
                    j += 1
                } else if j < components.count, fnmatch(components[j], parts[i], flags) == 0 {
                    i += 1
                    j += 1
                } else if let star {
                    retry += 1
                    i = retry
                    j = star + 1
                } else {
                    return false
                }
            }
            return j == components.count
        }
    }

    private let rules: [Rule]
    private let flags: Int32

    public init(_ contents: String, ignoreCase: Bool = false) {
        rules = contents.split(whereSeparator: \.isNewline).compactMap(Rule.init)
        flags = FNM_PATHNAME | (ignoreCase ? FNM_CASEFOLD : 0)
    }

    public func ignored(_ path: String, isDirectory: Bool) -> Bool? {
        guard !rules.isEmpty else { return nil }
        let name = (path as NSString).lastPathComponent
        for rule in rules.reversed() where isDirectory || !rule.directoryOnly {
            if rule.matches(path, name: name, flags: flags) { return !rule.negated }
        }
        return nil
    }
}
