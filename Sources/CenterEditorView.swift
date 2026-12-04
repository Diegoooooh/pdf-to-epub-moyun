import SwiftUI
import AppKit

struct CenterEditorView: View {
    @ObservedObject var vm: AppViewModel

    enum BottomDrawerTab: Int {
        case aiChat = 0
        case footnotes = 1
    }

    @State private var bottomTab: BottomDrawerTab = .aiChat
    @State private var isBottomDrawerExpanded: Bool = true
    @State private var showAIChatHistory: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            if let chapter = vm.currentChapter {
                chapterTopBar(chapter: chapter)
                Divider()

                filterBar
                Divider()

                // UUID-keyed Block List (maximum vertical reading/editing space!)
                let visibleBlocks = filteredBlocks(in: chapter)
                let lastBlockID = chapter.blocks.last?.id
                let firstBlockID = chapter.blocks.first?.id

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(visibleBlocks) { block in
                            blockCard(
                                chapterID: chapter.id,
                                block: block,
                                isFirst: block.id == firstBlockID,
                                isLast: block.id == lastBlockID
                            )
                        }

                        HStack(spacing: 10) {
                            Button {
                                vm.insertBlockAfter(blockID: chapter.blocks.last?.id, kind: .paragraph)
                            } label: {
                                Label("加正文", systemImage: "plus")
                            }
                            Button {
                                vm.insertBlockAfter(blockID: chapter.blocks.last?.id, kind: .kaitiQuote)
                            } label: {
                                Label("加楷体引文", systemImage: "text.quote")
                            }
                            Button {
                                vm.insertBlockAfter(blockID: chapter.blocks.last?.id, kind: .kaitiLetter)
                            } label: {
                                Label("加楷体信件", systemImage: "envelope")
                            }
                            Button {
                                vm.insertBlockAfter(blockID: chapter.blocks.last?.id, kind: .divider)
                            } label: {
                                Label("加分隔符", systemImage: "minus")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.vertical, 12)
                    }
                    .padding(12)
                }

                Divider()

                // Unified Collapsible Bottom Drawer (AI 修改对话 | 本章脚注)
                unifiedBottomDrawer(chapter: chapter)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("请在左侧选择一个章节开始精修")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 420, idealWidth: 560)
    }

    // MARK: - Streamlined Top Bar (Consolidated Batch Tools, Zero Duplicate Buttons!)

    private func chapterTopBar(chapter: BookChapter) -> some View {
        HStack(spacing: 8) {
            TextField("输入章节标题", text: vm.chapterTitleBinding(chapterID: chapter.id))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13.5, weight: .semibold))

            Menu {
                Button {
                    vm.batchReflowParagraphs3to4Sentences(wholeBook: false)
                } label: {
                    Label("智能分段（当前章 · 3–4 句/段）", systemImage: "text.alignleft")
                }
                Button {
                    vm.batchReflowParagraphs3to4Sentences(wholeBook: true)
                } label: {
                    Label("智能分段（全书 · 3–4 句/段）", systemImage: "books.vertical")
                }
                Divider()
                Button {
                    vm.batchSmartJoinCurrentChapter()
                } label: {
                    Label("合并本章断行 / 跨页断句", systemImage: "arrow.triangle.merge")
                }
                Button {
                    vm.batchSmartJoinWholeBook()
                } label: {
                    Label("合并全书断行 / 跨页断句", systemImage: "text.badge.checkmark")
                }
                Button {
                    vm.batchAutoTagKaitiInCurrentChapter()
                } label: {
                    Label("自动识别本章楷体/仿宋（0 Token）", systemImage: "text.quote")
                }
                Button {
                    vm.batchAutoTagKaitiWholeBook()
                } label: {
                    Label("自动识别全书楷体/仿宋（0 Token）", systemImage: "text.book.closed")
                }
                Button {
                    vm.batchExtractFootnotesInCurrentChapter()
                } label: {
                    Label("提取本章页底脚注", systemImage: "number.square")
                }
                Divider()
                Button {
                    vm.renumberFootnotes(wholeBook: false)
                } label: {
                    Label("按章重排脚注（本章 · 从 1 编号）", systemImage: "list.number")
                }
                Button {
                    vm.renumberFootnotes(wholeBook: true)
                } label: {
                    Label("按章重排全书脚注（修复旧存档）", systemImage: "books.vertical.fill")
                }
                Button {
                    vm.locateMissingFootnoteAnchorsWithAI(wholeBook: false)
                } label: {
                    Label("AI 补定位漏锚脚注（本章）", systemImage: "sparkles")
                }
                Button {
                    vm.locateMissingFootnoteAnchorsWithAI(wholeBook: true)
                } label: {
                    Label("AI 补定位漏锚脚注（全书）", systemImage: "wand.and.stars")
                }
            } label: {
                Label("批量整理", systemImage: "wand.and.rays")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()

            Text("\(chapter.blocks.count) 块")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.caption)
            TextField("筛选本章内容...", text: $vm.blockFilterText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !vm.blockFilterText.isEmpty {
                Button {
                    vm.blockFilterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Picker("筛选类型", selection: $vm.blockKindFilter) {
                Text("全部类型").tag(BlockKind?.none)
                ForEach(BlockKind.allCases) { kind in
                    Text(kind.rawValue).tag(BlockKind?.some(kind))
                }
            }
            .labelsHidden()
            .frame(width: 108)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func filteredBlocks(in chapter: BookChapter) -> [ContentBlock] {
        chapter.blocks.filter { block in
            if let kindFilter = vm.blockKindFilter, block.kind != kindFilter {
                return false
            }
            if !vm.blockFilterText.isEmpty {
                let q = vm.blockFilterText.lowercased()
                let matchText = block.text.lowercased().contains(q)
                let matchCap = (block.imageCaption ?? "").lowercased().contains(q)
                if !matchText && !matchCap { return false }
            }
            return true
        }
    }

    // MARK: - Block Card (100% UUID-Safe)

    private func blockCard(chapterID: UUID, block: ContentBlock, isFirst: Bool, isLast: Bool) -> some View {
        let isSelected = vm.selectedBlockID == block.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("", selection: vm.blockKindBinding(chapterID: chapterID, blockID: block.id)) {
                    ForEach(BlockKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 100)
                .controlSize(.small)

                Button {
                    vm.updateBlockKind(blockID: block.id, kind: block.kind == .kaitiQuote ? .paragraph : .kaitiQuote)
                } label: {
                    Text("楷引")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(block.kind == .kaitiQuote ? .teal : .secondary)
                .controlSize(.mini)
                .help("一键切换为「楷体引文」")

                Button {
                    vm.updateBlockKind(blockID: block.id, kind: block.kind == .kaitiLetter ? .paragraph : .kaitiLetter)
                } label: {
                    Text("楷信")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(block.kind == .kaitiLetter ? .orange : .secondary)
                .controlSize(.mini)
                .help("一键切换为「楷体信件」")

                Text("P.\(block.sourcePage)")
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())

                if block.isFromOCR {
                    Text("OCR")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                }

                if let note = block.autoTagNote {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.teal)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 4) {
                    if !isLast && block.kind != .image && block.kind != .table {
                        Button {
                            vm.mergeBlockWithNext(blockID: block.id)
                        } label: {
                            Image(systemName: "arrow.down.to.line.compact")
                        }
                        .help("与下一段合并（修复断句）")
                    }

                    if !isFirst {
                        Button {
                            vm.splitChapterAtBlock(blockID: block.id)
                        } label: {
                            Image(systemName: "scissors")
                        }
                        .help("从本段开始拆分为新章节")
                    }

                    if block.kind == .paragraph || block.kind == .kaitiQuote {
                        Button {
                            vm.convertBlockToFootnote(blockID: block.id)
                        } label: {
                            Image(systemName: "number.square")
                        }
                        .help("将本段移入本章 Kindle 弹窗脚注")
                    }

                    Button {
                        vm.insertBlockAfter(blockID: block.id, kind: .paragraph)
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .help("在下方插入新段落")

                    Button(role: .destructive) {
                        vm.deleteBlock(blockID: block.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("删除此块")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            switch block.kind {
            case .image:
                VStack(alignment: .leading, spacing: 6) {
                    if let data = block.imageData, let nsImg = NSImage(data: data) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    TextField("可选：添加图片注解（留空则不显示图注）", text: vm.blockImageCaptionBinding(chapterID: chapterID, blockID: block.id))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                }

            case .table:
                if let rows = block.tableRows {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(rows.prefix(6).enumerated()), id: \.offset) { rIdx, row in
                            HStack(spacing: 6) {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                    Text(cell)
                                        .font(.system(size: 11, weight: rIdx == 0 ? .bold : .regular))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 2)
                            if rIdx == 0 { Divider() }
                        }
                        if rows.count > 6 {
                            Text("... 共 \(rows.count) 行，导出时将渲染为完整学术三线表")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .background(Color.green.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }

            case .divider:
                HStack {
                    Spacer()
                    Text("❖  ❖  ❖  节间装饰分隔符")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 6)

            default:
                let editorFont: Font = {
                    switch block.kind {
                    case .heading1: return .system(size: 15, weight: .bold)
                    case .heading2: return .system(size: 14, weight: .semibold)
                    case .heading3: return .system(size: 13, weight: .semibold)
                    case .kaitiQuote, .kaitiLetter:
                        return .custom("STKaiti", size: 14)
                    default:
                        return .system(size: 13)
                    }
                }()

                TextEditor(text: vm.blockTextBinding(chapterID: chapterID, blockID: block.id))
                    .font(editorFont)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: block.kind == .heading1 || block.kind == .heading2 || block.kind == .heading3 ? 34 : 58, maxHeight: 200)
                    .padding(4)
                    .background(blockBackground(for: block.kind))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(blockBorderColor(for: block.kind), lineWidth: block.kind.isKaiti ? 1.2 : 0.6)
                    )
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(isSelected ? 0.95 : 0.65))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.18), lineWidth: isSelected ? 1.5 : 1)
        )
        .onTapGesture {
            vm.selectedBlockID = block.id
        }
    }

    private func blockBackground(for kind: BlockKind) -> Color {
        switch kind {
        case .kaitiQuote: return Color.teal.opacity(0.06)
        case .kaitiLetter: return Color.orange.opacity(0.06)
        case .heading1, .heading2, .heading3: return Color.indigo.opacity(0.05)
        default: return Color(nsColor: .textBackgroundColor)
        }
    }

    private func blockBorderColor(for kind: BlockKind) -> Color {
        switch kind {
        case .kaitiQuote: return Color.teal.opacity(0.45)
        case .kaitiLetter: return Color.orange.opacity(0.45)
        default: return Color.secondary.opacity(0.22)
        }
    }

    // MARK: - Unified Collapsible Bottom Tab Drawer (AI 修改对话 | 本章脚注)

    private func unifiedBottomDrawer(chapter: BookChapter) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $bottomTab) {
                    Label("AI 修改对话", systemImage: "sparkles").tag(BottomDrawerTab.aiChat)
                    Label("本章脚注 (\(chapter.footnotes.count))", systemImage: "number.square").tag(BottomDrawerTab.footnotes)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 225)
                .controlSize(.small)
                .onChange(of: bottomTab) { _, _ in
                    if !isBottomDrawerExpanded {
                        withAnimation(.easeInOut(duration: 0.15)) { isBottomDrawerExpanded = true }
                    }
                }

                if isBottomDrawerExpanded && bottomTab == .aiChat {
                    Picker("作用范围", selection: $vm.aiChatScope) {
                        ForEach(AIChatScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .controlSize(.small)
                }

                Spacer()

                if isBottomDrawerExpanded && bottomTab == .footnotes {
                    let unanchoredCount = FootnoteEngine.unanchoredFootnoteIDs(in: chapter).count
                    if unanchoredCount > 0 {
                        Button {
                            vm.locateMissingFootnoteAnchorsWithAI(wholeBook: false)
                        } label: {
                            Label("AI 补定位 (\(unanchoredCount))", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.mini)
                        .help("仅对未在正文找到上标锚点的 \(unanchoredCount) 条脚注调用 AI 按语境精准定位插入")
                    }

                    Button {
                        vm.renumberFootnotes(wholeBook: false)
                    } label: {
                        Label("重排", systemImage: "list.number")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("按本章阅读顺序从 1 重新编排所有脚注编号")

                    Button {
                        vm.addFootnoteToCurrentChapter()
                    } label: {
                        Label("新增脚注", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else if isBottomDrawerExpanded && bottomTab == .aiChat && !vm.aiChatMessages.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showAIChatHistory.toggle()
                        }
                    } label: {
                        Image(systemName: showAIChatHistory ? "text.bubble.fill" : "text.bubble")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help(showAIChatHistory ? "隐藏对话记录" : "显示对话记录")

                    Button {
                        vm.aiChatMessages.removeAll()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("清空对话记录")
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isBottomDrawerExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isBottomDrawerExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(isBottomDrawerExpanded ? "收起底部面板（扩大编辑区）" : "展开底部面板")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            if isBottomDrawerExpanded {
                Divider()
                if bottomTab == .aiChat {
                    aiChatDrawerBody
                } else {
                    footnotesDrawerBody(chapter: chapter)
                }
            }
        }
    }

    private var aiChatDrawerBody: some View {
        VStack(spacing: 0) {
            if showAIChatHistory && !vm.aiChatMessages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(vm.aiChatMessages) { msg in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: msg.role == .user ? "person.circle.fill" : (msg.role == .error ? "exclamationmark.triangle.fill" : "sparkles"))
                                        .font(.caption)
                                        .foregroundStyle(msg.role == .user ? .blue : (msg.role == .error ? .red : .purple))
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(msg.role == .user ? "你 · \(msg.scopeLabel)" : (msg.role == .error ? "执行失败" : "AI · \(msg.scopeLabel)"))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(msg.text)
                                            .font(.system(size: 12))
                                            .foregroundStyle(msg.role == .error ? .red : .primary)
                                            .textSelection(.enabled)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .id(msg.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 110)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.75))
                    .onChange(of: vm.aiChatMessages.count) { _, _ in
                        if let lastID = vm.aiChatMessages.last?.id {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
                Divider()
            }

            HStack(spacing: 8) {
                if vm.isAIChatBusy {
                    ProgressView()
                        .controlSize(.small)
                    Text(vm.aiChatProgressText.isEmpty ? "AI 处理中..." : vm.aiChatProgressText)
                        .font(.caption)
                        .foregroundStyle(.purple)
                        .lineLimit(1)
                    Spacer()
                    Button("停止", role: .destructive) {
                        vm.cancelAIChatTask()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    TextField("输入修改要求（如：重构全书目录层级 / 把本章引文标楷体 / 删去页眉…）", text: $vm.aiChatInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit {
                            vm.submitAIChatInstruction()
                        }
                    Button {
                        vm.submitAIChatInstruction()
                    } label: {
                        Label("执行", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.small)
                    .disabled(vm.aiChatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private func footnotesDrawerBody(chapter: BookChapter) -> some View {
        let unanchoredIDs = FootnoteEngine.unanchoredFootnoteIDs(in: chapter)
        return Group {
            if chapter.footnotes.isEmpty {
                HStack {
                    Text("本章暂无弹窗脚注（正文中使用 [[fn:1]] 即可自动绑定）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Array(chapter.footnotes.enumerated()), id: \.element.id) { idx, fn in
                            HStack(alignment: .center, spacing: 6) {
                                TextField("编号", text: vm.footnoteMarkerBinding(chapterID: chapter.id, footnoteID: fn.id))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 44)
                                    .font(.caption)

                                if unanchoredIDs.contains(fn.id) {
                                    Text("未锚定")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                        .help("正文中暂未找到此脚注的上标锚点，可点击上方「AI 补定位」或手动在正文输入 [[fn:\(fn.marker)]]")
                                }

                                TextField("注释内容", text: vm.footnoteTextBinding(chapterID: chapter.id, footnoteID: fn.id))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)

                                if idx > 0 {
                                    Button {
                                        vm.mergeFootnoteWithPrevious(id: fn.id)
                                    } label: {
                                        Image(systemName: "arrow.up.to.line.compact")
                                            .font(.caption)
                                            .foregroundStyle(.teal)
                                    }
                                    .buttonStyle(.plain)
                                    .help("合并到上一条脚注（用于手动拼接跨页续注）")
                                }

                                Button(role: .destructive) {
                                    vm.deleteFootnote(id: fn.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("删除此脚注并自动重排本章编号")
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 145)
            }
        }
    }
}
