import SwiftUI

/// Uses Foundation's Markdown parser so inline styles and block structure agree.
struct SessionMarkdown: View {
    let source: String
    @State private var document: RenderedMarkdown?

    init(source: String) {
        self.source = source
        _document = State(initialValue: RenderedMarkdown.cached(source))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let document {
                ForEach(document.blocks) { block in
                    HStack(alignment: .top, spacing: 8) {
                        if block.quoted {
                            Capsule().fill(.secondary.opacity(0.45)).frame(width: 3).accessibilityHidden(true)
                        }
                        if let marker = block.marker {
                            Text(verbatim: marker).monospacedDigit().foregroundStyle(.primary.opacity(0.72))
                        }
                        content(block)
                    }
                    .padding(.leading, CGFloat(min(block.depth, 4)) * 15)
                    .padding(.top, block.spacing)
                }
            } else if !source.isEmpty {
                // Reserve space without flashing raw markup before the first parse completes.
                Text(verbatim: String(source.prefix(200))).lineLimit(3)
                    .redacted(reason: .placeholder).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: source) {
            let text = source
            if let cached = RenderedMarkdown.cached(text) { document = cached; return }
            let work = Task.detached(priority: .userInitiated) { RenderedMarkdown.parse(text) }
            let parsed = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { document = parsed }
        }
    }

    /// Formats ahead of display, so a row opens as it will stay and at its real height.
    static func warm(_ sources: [String]) async {
        let work = Task.detached(priority: .userInitiated) {
            for source in sources where RenderedMarkdown.cached(source) == nil {
                if Task.isCancelled { return }
                _ = RenderedMarkdown.parse(source)
            }
        }
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    @ViewBuilder private func content(_ block: RenderedMarkdown.Block) -> some View {
        switch block.content {
        case .text(let text, let level):
            Text(text)
                .font(level.map { $0 == 1 ? Font.title2.bold() : $0 == 2 ? Font.title3.bold() : Font.headline } ?? .body)
                .lineSpacing(3)
                .tint(Color(uiColor: .link))
                .accessibilityAddTraits(level == nil ? [] : .isHeader)
                .textSelection(.enabled)
        case .code(let language, let source, let highlighted):
            MarkdownCodeBlock(language: language, source: source, highlighted: highlighted)
        case .table(let table):
            MarkdownTableView(table: table)
        case .divider:
            Divider().accessibilityHidden(true)
        }
    }
}

private final class RenderedMarkdown: Sendable {
    struct Table: Sendable {
        let columns: [PresentationIntent.TableColumn]
        var rows: [[AttributedString]] = []
    }

    enum Content: Sendable {
        case text(AttributedString, heading: Int?)
        case code(language: String, source: String, highlighted: AttributedString)
        case table(Table)
        case divider
    }

    struct Block: Identifiable, Sendable {
        let id: Int
        var content: Content
        var marker: String?
        var depth = 0
        var quoted = false
        var spacing: CGFloat = 12
    }

    let blocks: [Block]
    private init(_ blocks: [Block]) { self.blocks = blocks }

    private static let cache: NSCache<NSString, RenderedMarkdown> = {
        let cache = NSCache<NSString, RenderedMarkdown>()
        cache.countLimit = 600
        cache.totalCostLimit = 8_000_000
        return cache
    }()

    static func cached(_ source: String) -> RenderedMarkdown? { cache.object(forKey: source as NSString) }

    static func parse(_ source: String) -> RenderedMarkdown {
        guard let parsed = try? AttributedString(markdown: source) else {
            return RenderedMarkdown([Block(id: 0, content: .text(AttributedString(source), heading: nil), spacing: 0)])
        }
        var blocks: [Block] = []
        var seenItems = Set<Int>()
        var lastList: Int?
        var table: Table?
        var tableID: Int?
        var tableBlock: Block?

        func flushTable() {
            if let table, var block = tableBlock {
                block.content = .table(table)
                blocks.append(block)
            }
            table = nil
            tableID = nil
            tableBlock = nil
        }

        for (id, run) in parsed.runs[\.presentationIntent].enumerated() {
            if Task.isCancelled { return RenderedMarkdown([]) }
            var heading: Int?
            var fence: String?
            var divider = false
            var quoted = false
            var itemID: Int?
            var marker: String?
            var ordinal = 1
            var listDepth = 0
            var listID: Int?
            var tableIntent: Int?
            var columns: [PresentationIntent.TableColumn] = []
            var row = 0, column = 0
            for component in run.0?.components ?? [] {
                switch component.kind {
                case .header(let level): heading = level
                case .codeBlock(let language): fence = language ?? ""
                case .blockQuote: quoted = true
                case .thematicBreak: divider = true
                case .listItem(let n):
                    listDepth += 1
                    if itemID == nil { itemID = component.identity; ordinal = n }
                case .orderedList, .unorderedList:
                    if listID == nil {
                        listID = component.identity
                        marker = component.kind == .orderedList ? "\(ordinal)." : "•"
                    }
                case .table(let schema): tableIntent = component.identity; columns = schema
                case .tableRow(let index): row = index
                case .tableCell(let index): column = index
                default: break
                }
            }
            if tableID != tableIntent { flushTable() }
            let firstInItem = itemID.map { seenItems.insert($0).inserted } ?? false
            let indent = max(0, listDepth - (firstInItem ? 1 : 0))
            let spacing: CGFloat = blocks.isEmpty ? 0 : heading != nil ? 18 : listID != nil && listID == lastList ? 5 : 12
            let value = AttributedString(parsed[run.1])
            let content: Content
            if let tableIntent {
                if table == nil {
                    tableID = tableIntent
                    table = Table(columns: columns)
                    tableBlock = Block(id: id, content: .divider, marker: firstInItem ? marker : nil,
                                       depth: indent, quoted: quoted, spacing: spacing)
                }
                if column >= 0, column < columns.count {
                    while (table?.rows.count ?? 0) <= row {
                        table?.rows.append(Array(repeating: AttributedString(), count: columns.count))
                    }
                    table?.rows[row][column] = styledInlines(value)
                }
                lastList = listID
                continue
            } else if let fence {
                let literal = String(value.characters)
                let display = literal.hasSuffix("\n") ? String(literal.dropLast()) : literal
                content = .code(language: fence, source: literal, highlighted: SessionCode.highlighted(display, language: fence))
            } else if divider {
                content = .divider
            } else {
                content = .text(styledInlines(value), heading: heading)
            }
            blocks.append(Block(id: id, content: content, marker: firstInItem ? marker : nil,
                                depth: indent, quoted: quoted, spacing: spacing))
            lastList = listID
        }
        flushTable()
        let rendered = RenderedMarkdown(blocks)
        if !Task.isCancelled { cache.setObject(rendered, forKey: source as NSString, cost: source.utf8.count) }
        return rendered
    }

    private static func styledInlines(_ source: AttributedString) -> AttributedString {
        var result = source
        for run in source.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                result[run.range].font = .system(.callout, design: .monospaced)
                result[run.range].backgroundColor = Color.primary.opacity(0.08)
            }
            if run.link != nil {
                result[run.range].foregroundColor = Color(uiColor: .link)
                result[run.range].underlineStyle = .single
            }
        }
        return result
    }
}

private struct MarkdownTableView: View {
    let table: RenderedMarkdown.Table
    @ScaledMetric(relativeTo: .subheadline) private var cellLimit: CGFloat = 210

    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(table.rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(table.columns.indices, id: \.self) { column in
                            let alignment = alignment(table.columns[column])
                            Text(table.rows[row][column])
                                .font(row == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
                                .frame(maxWidth: cellLimit, alignment: Alignment(horizontal: alignment, vertical: .top))
                                .padding(.vertical, 8).padding(.horizontal, 10)
                                .gridColumnAlignment(alignment)
                                .accessibilityAddTraits(row == 0 ? .isHeader : [])
                        }
                    }
                    .background(row == 0 ? ModernSurface.inset : .clear)
                    if row < table.rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .textSelection(.enabled).tint(Color(uiColor: .link))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)).allowsHitTesting(false) }
        }
    }

    private func alignment(_ column: PresentationIntent.TableColumn) -> HorizontalAlignment {
        switch column.alignment {
        case .right: .trailing
        case .center: .center
        default: .leading
        }
    }
}

private struct MarkdownCodeBlock: View {
    let language: String
    let source: String
    let highlighted: AttributedString
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "Code" : language).font(.footnote.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    UIPasteboard.general.string = source
                    copied = true
                    AccessibilityNotification.Announcement("Code copied").post()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium)).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Copy code")
                .buttonStyle(.plain)
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
                }
            }
            .foregroundStyle(.primary.opacity(0.72)).padding(.horizontal, 12)
            Divider()
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(.callout.monospaced()).lineSpacing(2).fixedSize()
                    .textSelection(.enabled).padding(12)
            }
        }
        .background(ModernSurface.inset, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.2)).allowsHitTesting(false) }
    }
}
