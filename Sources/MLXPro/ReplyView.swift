import SwiftUI

/// Renders all assistant turns, independent of the model, adapter, and inference backend.
struct ReplyView: View {
    let name: String
    let source: String
    var isStreaming = false
    var hitReplyLimit = false
    @State private var showSource = false
    @StateObject private var renderer = ReplyRenderer()

    var body: some View {
        let blocks = renderer.blocks
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                if !source.isEmpty {
                    Button {
                        showSource.toggle()
                    } label: {
                        Label(showSource ? "Show formatted reply" : "Show Markdown",
                              systemImage: showSource ? "textformat" : "chevron.left.forwardslash.chevron.right")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(showSource ? Color.brass : Color.secondary)
                    .help(showSource ? "Show formatted reply" : "Show Markdown")
                    CopyText(value: source, label: "Copy Markdown")
                }
            }.labelStyle(.iconOnly)
            if !isStreaming && source.allSatisfy(\.isWhitespace) && !showSource {
                Text("The model returned no text.").foregroundStyle(.secondary)
            } else if source.isEmpty || (blocks.isEmpty && !showSource) {
                ProgressView().controlSize(.small)
            } else if showSource {
                Text(verbatim: source).font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(blocks.indices, id: \.self) { index in
                        ReplyBlockView(block: blocks[index])
                            .equatable()
                            .padding(.top, index == 0 ? 0 : blocks[index].depth > 0 ? 5 : 11)
                    }
                }
                .textSelection(.enabled)
            }
            if hitReplyLimit {
                Label("Reply limit reached. Ask the model to continue or increase the limit.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { renderer.display(source) }
        .onChange(of: source) { _, updated in renderer.display(updated) }
        .onDisappear { renderer.cancel() }
    }
}

private struct ReplyBlockView: View, Equatable {
    let block: ReplyBlock

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if block.depth > 0 {
                Text(verbatim: block.marker ?? "")
                    .monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 16, alignment: .trailing)
            }
            content
                .padding(.leading, block.quoted ? 12 : 0)
                .overlay(alignment: .leading) {
                    if block.quoted { Capsule().fill(Color.brass.opacity(0.65)).frame(width: 3) }
                }
        }
        .font(.system(size: 15))
        .padding(.leading, CGFloat(min(6, max(0, block.depth - 1))) * 21)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch block.content {
        case .prose(let text, let heading):
            if let heading {
                Text(text)
                    .font(.system(size: heading == 1 ? 22 : heading == 2 ? 19 : 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(text).lineSpacing(3)
            }
        case .rule:
            Rectangle().fill(.quaternary).frame(height: 1).padding(.vertical, 3)
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(verbatim: language ?? "Code").font(.caption.weight(.medium)).lineLimit(1)
                    Spacer()
                    CopyText(value: code, label: "Copy code")
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.primary.opacity(0.045))
                Divider()
                ScrollView(.horizontal) {
                    Text(verbatim: code)
                        .font(.system(size: 13, design: .monospaced)).lineSpacing(3)
                        .fixedSize().padding(12)
                }
            }
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.primary.opacity(0.10)))
        case .table(let table):
            ScrollView(.horizontal) {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(table.rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(table.columns.indices, id: \.self) { col in
                                let placement = alignment(table.columns[col])
                                Text(table.rows[row][col])
                                    .font(.system(size: 14, weight: row == 0 ? .semibold : .regular))
                                    .frame(maxWidth: 320, alignment: Alignment(horizontal: placement, vertical: .center))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .gridColumnAlignment(placement)
                            }
                        }
                        .background(.primary.opacity(row == 0 ? 0.075 : row.isMultiple(of: 2) ? 0.025 : 0))
                        if row != table.rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .clipShape(.rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.12)))
            }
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

struct CopyText: View {
    let value: String
    let label: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
        } label: {
            Label(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(copied ? "Copied" : label)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
