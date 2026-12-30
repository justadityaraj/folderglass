import AppKit
import FolderglassCore
import SwiftUI
import UniformTypeIdentifiers

public struct PreviewView: View {
    @ObservedObject var model: PreviewModel
    @ViewState private var tab: Tab?

    enum Tab: String, CaseIterable, Identifiable {
        case contents = "Contents", largest = "Largest", recent = "Recent", readme = "README", images = "Images"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .contents: localized("Contents")
            case .largest: localized("Largest")
            case .recent: localized("Recent")
            case .readme: localized("README")
            case .images: localized("Images")
            }
        }

        static func matching(_ start: UserSettings.StartTab) -> Tab? {
            switch start {
            case .automatic: nil
            case .contents: .contents
            case .largest: .largest
            case .recent: .recent
            case .readme: .readme
            case .images: .images
            }
        }
    }

    public init(model: PreviewModel, tab: String? = nil) {
        self.model = model
        _tab = State(initialValue: tab.flatMap(Tab.init(rawValue:)))
    }

    public var body: some View {
        Group {
            if model.isDataless {
                ContentUnavailableView(localized("Not downloaded"), systemImage: "icloud", description: Text(model.url.lastPathComponent))
            } else if model.content == .markdown {
                MarkdownView(blocks: model.readme)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if !model.settings.compactHeader, let summary = model.summary, !summary.kinds.isEmpty {
                        TypeBreakdown(kinds: summary.kinds)
                    }
                    if let git = model.git { GitCard(git: git) }
                    tabs
                }
                .padding(18)
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(Color(nsColor: .windowBackgroundColor))

    }

    private var availableTabs: [Tab] {
        var tabs: [Tab] = [.contents, .largest, .recent]
        if !model.readme.isEmpty { tabs.append(.readme) }
        if model.content == .folder, (model.summary?.imageCount ?? 0) > 0 { tabs.append(.images) }
        return tabs
    }

    private var defaultTab: Tab {
        if let chosen = Tab.matching(model.settings.startTab), availableTabs.contains(chosen) { return chosen }
        if model.content == .folder, model.summary?.isMostlyImages == true { return .images }
        if model.git != nil, !model.readme.isEmpty { return .readme }
        return .contents
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if model.settings.compactHeader {
                Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle).help(model.title)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(subtitle)
            } else {
                Image(nsImage: model.icon)
                    .resizable()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title).font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let summary = model.summary, !summary.isComplete, !summary.hitLimit {
                ProgressView().controlSize(.small)
            } else if model.summary == nil, !model.failed {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var subtitle: String {
        guard let summary = model.summary else { return model.failed ? localized("Couldn't read this archive") : localized("Scanning…") }
        var parts = [localized("\(summary.fileCount) files")]
        if summary.folderCount > 0 { parts.append(localized("\(summary.folderCount) folders")) }
        parts.append(Format.bytes(summary.totalSize))
        if summary.datalessCount > 0 { parts.append(localized("\(summary.datalessCount) not downloaded")) }
        if let folder = summary.archiveFolder { parts.append(localized("all inside \(folder)/")) }
        if let latest = summary.latestModified { parts.append(localized("updated \(Format.relative(latest))")) }
        if model.topLevelOnly { parts.append(localized("network drive, top level only")) }
        if summary.hitLimit { parts.append(localized("stopped early, folder is huge")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var tabs: some View {
        let selected = tab.flatMap { availableTabs.contains($0) ? $0 : nil } ?? defaultTab
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: Binding(get: { selected }, set: { tab = $0 })) {
                ForEach(availableTabs) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Group {
                switch selected {
                case .contents:
                    VStack(alignment: .leading, spacing: 6) {
                        FileTable(
                            items: model.summary?.children ?? [], showsFolder: false, initialSort: FileTable.SortKey(model.settings.contentsSort),
                            root: model.content == .folder && !model.topLevelOnly ? model.url : nil,
                            totals: model.summary?.folderTotals ?? [:]
                        )
                        if let summary = model.summary, summary.childCount > summary.children.count {
                            Text(localized("Showing the \(summary.children.count) largest of \(summary.childCount) items")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .largest: FileTable(items: model.summary?.largest ?? [], showsFolder: true, initialSort: .size)
                case .recent: FileTable(items: model.summary?.recent ?? [], showsFolder: true, initialSort: .modified)
                case .readme: MarkdownView(blocks: model.readme).clipShape(RoundedRectangle(cornerRadius: 8))
                case .images: ImageGrid(root: model.url, items: model.summary?.images ?? [], total: model.summary?.imageCount ?? 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TypeBreakdown: View {
    let kinds: [KindTotal]

    var body: some View {
        let total = max(1, kinds.reduce(Int64(0)) { $0 + $1.size })
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(kinds, id: \.kind) { kind in
                        Rectangle()
                            .fill(Format.color(kind.kind))
                            .frame(width: max(3, geometry.size.width * CGFloat(kind.size) / CGFloat(total) - 2))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())

            HStack(spacing: 14) {
                ForEach(kinds.prefix(6), id: \.kind) { kind in
                    HStack(spacing: 5) {
                        Circle().fill(Format.color(kind.kind)).frame(width: 8, height: 8)
                        Text(Format.title(kind.kind)).font(.caption.weight(.medium))
                        Text("\(Format.bytes(kind.size)) · \(kind.count.formatted())").font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
            }
        }
    }
}

struct GitCard: View {
    let git: GitInfo

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(git.branch ?? localized("detached at \(String(git.head?.prefix(7) ?? "?"))")).font(.callout.weight(.semibold))
                    if let status = git.status, !Format.gitStatus(status).isEmpty {
                        Text(Format.gitStatus(status))
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(status.isClean ? Color.green.opacity(0.18) : Color.orange.opacity(0.2)))
                    }
                    if let remote = git.remote {
                        Text(remote).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let commit = git.lastCommit {
                    Text(commit.subject).font(.callout).lineLimit(1)
                    Text([String(commit.hash.prefix(7)), commit.author, commit.date.map(Format.relative)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}

struct FileTable: View {
    enum SortKey {
        case name, folder, size, items, modified

        init(_ sort: UserSettings.ContentsSort) {
            switch sort {
            case .size: self = .size
            case .name: self = .name
            case .modified: self = .modified
            case .items: self = .items
            }
        }
    }

    private enum Listing {
        case loading, unavailable, loaded([FolderScanner.Child])
    }

    private struct Row: Identifiable {
        let item: FileItem
        let depth: Int
        let counted: Bool
        var id: String { item.path }
    }

    let items: [FileItem]
    let showsFolder: Bool
    let root: URL?
    let totals: [String: FileItem]
    @ViewState private var listings: [String: Listing] = [:]
    @ViewState private var selected: FileItem?
    @FocusState private var focused: Bool
    @ViewState private var key: SortKey
    @ViewState private var ascending: Bool

    init(items: [FileItem], showsFolder: Bool, initialSort: SortKey, root: URL? = nil, totals: [String: FileItem] = [:]) {
        self.root = root
        self.totals = totals
        self.items = items
        self.showsFolder = showsFolder
        _key = State(initialValue: initialSort)
        _ascending = State(initialValue: initialSort == .name || initialSort == .folder)
    }

    private var columns: [SortKey] { showsFolder ? [.name, .folder, .size, .modified] : [.name, .size, .items, .modified] }

    private func sorted(_ items: [FileItem]) -> [FileItem] {
        let ordered: [FileItem]
        switch key {
        case .name: ordered = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .folder: ordered = items.sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
        case .size: ordered = items.sorted { $0.size < $1.size }
        case .items: ordered = items.sorted { $0.itemCount < $1.itemCount }
        case .modified: ordered = items.sorted { $0.sortDate < $1.sortDate }
        }
        return ascending ? ordered : ordered.reversed()
    }

    private var rows: [Row] {
        var result: [Row] = []
        func append(_ items: [FileItem], depth: Int, missing: Set<String> = []) {
            for item in sorted(items) {
                result.append(Row(item: item, depth: depth, counted: !missing.contains(item.path)))
                guard case .loaded(let children) = listings[item.path] else { continue }
                var unknown = Set<String>()
                let resolved = children.map { child -> FileItem in
                    guard child.needsTotal else { return child.item }
                    if let total = totals[child.item.path] { return total }
                    unknown.insert(child.item.path)
                    return child.item
                }
                append(resolved, depth: depth + 1, missing: unknown)
            }
        }
        append(items, depth: 0)
        return result
    }

    private func canExpand(_ item: FileItem) -> Bool {
        guard let root, item.isDirectory else { return false }
        return !FolderScanner.skippedFolders.contains(root.appending(path: item.path).path)
    }

    private func toggle(_ item: FileItem) {
        focused = true
        selected = item
        if listings[item.path] == nil {
            listings[item.path] = .loading
        } else {
            listings = listings.filter { $0.key != item.path && !$0.key.hasPrefix(item.path + "/") }
        }
    }

    private func load(_ path: String) async {
        guard let root, case .loading = listings[path] else { return }
        let job = Task.detached(priority: .userInitiated) { try? FolderScanner.children(of: path, under: root) }
        let children = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        guard !Task.isCancelled, case .loading = listings[path] else { return }
        listings[path] = children.map(Listing.loaded) ?? .unavailable
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ForEach(columns, id: \.self) { column in
                    Button {
                        if key == column { ascending.toggle() } else { key = column; ascending = column == .name || column == .folder }
                    } label: {
                        HStack(spacing: 4) {
                            if Self.trailing(column) { Spacer(minLength: 0) }
                            Text(Self.title(column)).fontWeight(key == column ? .semibold : .regular)
                            if key == column { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.caption2.weight(.bold)) }
                            if !Self.trailing(column) { Spacer(minLength: 0) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(ColumnWidth(column: column))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        tableRow(row, index: index)
                    }
                }
            }
            .focusable(root != nil)
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.rightArrow) {
                guard let selected, canExpand(selected), listings[selected.path] == nil else { return .ignored }
                toggle(selected)
                return .handled
            }
            .onKeyPress(.leftArrow) {
                guard let selected, listings[selected.path] != nil else { return .ignored }
                toggle(selected)
                return .handled
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func tableRow(_ row: Row, index: Int) -> some View {
        let item = row.item
        let indent = CGFloat(min(row.depth, 6)) * 14
        let stripe = index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.045)
        let content = FileRow(item: item, columns: columns, indent: root == nil ? 0 : indent + 20, counted: row.counted)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(selected?.path == item.path ? Color.accentColor.opacity(0.18) : stripe)
            .contentShape(Rectangle())
        if root == nil {
            content
        } else {
            Button {
                focused = true
                selected = item
            } label: { content }
            .buttonStyle(.plain)
            .overlay(alignment: .leading) {
                if canExpand(item) {
                    let expanded = listings[item.path] != nil
                    Button { toggle(item) } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.bold)).frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, indent + 9)
                    .accessibilityLabel(expanded ? localized("Collapse folder") : localized("Expand folder"))
                    .task(id: expanded) { if expanded { await load(item.path) } }
                }
            }
            .overlay(alignment: .trailing) {
                if case .unavailable = listings[item.path] {
                    Image(systemName: "exclamationmark.triangle").help(localized("Couldn’t list folder"))
                }
            }
        }
    }

    static func title(_ column: SortKey) -> String {
        switch column {
        case .name: localized("Name")
        case .folder: localized("Folder")
        case .size: localized("Size")
        case .items: localized("Items")
        case .modified: localized("Modified")
        }
    }

    static func trailing(_ column: SortKey) -> Bool { column == .size || column == .items }
}

struct ColumnWidth: ViewModifier {
    let column: FileTable.SortKey

    func body(content: Content) -> some View {
        switch column {
        case .name: content.frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
        case .folder: content.frame(width: 170, alignment: .leading)
        case .size: content.frame(width: 76, alignment: .trailing)
        case .items: content.frame(width: 56, alignment: .trailing)
        case .modified: content.frame(width: 120, alignment: .leading)
        }
    }
}

struct FileRow: View {
    let item: FileItem
    let columns: [FileTable.SortKey]
    let indent: CGFloat
    let counted: Bool

    var body: some View {
        HStack(spacing: 12) {
            ForEach(columns, id: \.self) { column in
                Group {
                    if !counted, column != .name {
                        Text(column == .size ? localized("Not counted") : "").font(.caption).foregroundStyle(.secondary)
                    } else {
                        cell(column)
                    }
                }
                .modifier(ColumnWidth(column: column))
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func cell(_ column: FileTable.SortKey) -> some View {
        switch column {
        case .name:
            HStack(spacing: 6) {
                if indent > 0 { Color.clear.frame(width: indent - 6, height: 16) }
                Image(nsImage: Format.icon(for: item)).resizable().frame(width: 16, height: 16)
                Text(item.name).truncationMode(.middle)
                if item.isDataless { Label(localized("Not downloaded"), systemImage: "icloud").font(.caption).foregroundStyle(.secondary) }
            }
            .opacity(item.isHidden ? 0.55 : 1)
        case .folder: Text(item.folder).foregroundStyle(.secondary).truncationMode(.head)
        case .size: Text(item.isDirectory && item.isDataless ? "…" : Format.bytes(item.size)).monospacedDigit()
        case .items: Text(item.isDirectory && !item.isDataless ? item.itemCount.formatted() : "").monospacedDigit().foregroundStyle(.secondary)
        case .modified: Text(item.modified.map(Format.relative) ?? "").foregroundStyle(.secondary)
        }
    }
}

extension FileItem {
    var sortDate: Date { modified ?? .distantPast }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func relative(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func gitStatus(_ status: GitStatus) -> String {
        if status.isClean { return localized("clean") }
        return [
            status.staged ? localized("staged") : nil,
            status.modified > 0 ? localized("\(status.modified) modified") : nil,
            status.deleted > 0 ? localized("\(status.deleted) deleted") : nil,
            status.untracked.flatMap { $0 > 0 ? localized("\($0) new") : nil },
        ]
            .compactMap { $0 }.joined(separator: ", ")
    }

    static func title(_ kind: FileKind) -> String {
        switch kind {
        case .image: localized("Images")
        case .video: localized("Video")
        case .audio: localized("Audio")
        case .code: localized("Code")
        case .document: localized("Documents")
        case .archive: localized("Archives")
        case .other: localized("Other")
        }
    }

    static func color(_ kind: FileKind) -> Color {
        switch kind {
        case .image: Color(red: 0.91, green: 0.36, blue: 0.55)
        case .video: Color(red: 0.55, green: 0.40, blue: 0.95)
        case .audio: Color(red: 0.97, green: 0.62, blue: 0.20)
        case .code: Color(red: 0.20, green: 0.56, blue: 0.98)
        case .document: Color(red: 0.24, green: 0.74, blue: 0.48)
        case .archive: Color(red: 0.70, green: 0.52, blue: 0.36)
        case .other: Color(nsColor: .systemGray)
        }
    }

    @MainActor private static var icons: [String: NSImage] = [:]

    @MainActor static func icon(for item: FileItem) -> NSImage {
        let key = item.isDirectory ? "/" : (item.path as NSString).pathExtension.lowercased()
        if let cached = icons[key] { return cached }
        let icon = item.isDirectory ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(for: UTType(filenameExtension: key) ?? .data)
        icons[key] = icon
        return icon
    }

    @MainActor static func icon(for url: URL, content: PreviewModel.Content) -> NSImage {
        switch content {
        case .folder: NSWorkspace.shared.icon(forFile: url.path)
        case .zip: NSWorkspace.shared.icon(for: .zip)
        case .markdown: NSWorkspace.shared.icon(for: UTType(filenameExtension: "md") ?? .plainText)
        }
    }
}
