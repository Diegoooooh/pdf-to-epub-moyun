import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

struct LeftSidebarView: View {
    @ObservedObject var vm: AppViewModel
    @State private var editingChapterID: UUID? = nil
    @State private var isCoverDropTargeted: Bool = false
    @State private var isCoverHovered: Bool = false
    @State private var showCoverMenuPopover: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if let proj = vm.project {
                metadataSection(proj: proj)
                    .padding(12)
                Divider()

                HStack(spacing: 6) {
                    Label("目录结构", systemImage: "list.bullet.indent")
                        .font(.headline)
                    Spacer()
                    Text("\(proj.chapters.count) 章")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        vm.addBlankChapter()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("新增空白章节")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))

                // Multi-select batch action bar (appears automatically when 2+ chapters selected via ⌘ / ⇧)
                if vm.selectedChapterIDs.count >= 2 {
                    Divider()
                    HStack(spacing: 6) {
                        Text("已选 \(vm.selectedChapterIDs.count) 章")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.blue)
                        Spacer()
                        Button("合并") {
                            vm.batchMergeChapters(ids: vm.selectedChapterIDs)
                        }
                        .controlSize(.mini)
                        Menu("层级") {
                            Button("设为一级 (H1)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 1) }
                            Button("设为二级 (H2)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 2) }
                            Button("设为三级 (H3)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 3) }
                        }
                        .controlSize(.mini)
                        Button("删除", role: .destructive) {
                            vm.batchDeleteChapters(ids: vm.selectedChapterIDs)
                        }
                        .controlSize(.mini)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.08))
                }

                Divider()

                // Native macOS Multi-Selection (⌘/⇧) + Drag-and-Drop Reordering (.onMove)
                List(selection: $vm.selectedChapterIDs) {
                    ForEach(proj.chapters) { chapter in
                        let idx = proj.chapters.firstIndex(where: { $0.id == chapter.id }) ?? 0
                        chapterRow(chapter: chapter, index: idx, total: proj.chapters.count)
                            .tag(chapter.id)
                    }
                    .onMove { source, destination in
                        vm.moveChapters(from: source, to: destination)
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: vm.selectedChapterIDs) { _, newSet in
                    if newSet.count == 1, let only = newSet.first {
                        if vm.selectedChapterID != only { vm.selectedChapterID = only }
                    } else if let firstInOrder = proj.chapters.first(where: { newSet.contains($0.id) })?.id {
                        if vm.selectedChapterID == nil || !newSet.contains(vm.selectedChapterID!) {
                            vm.selectedChapterID = firstInOrder
                        }
                    }
                }
                .onChange(of: vm.selectedChapterID) { _, newID in
                    if let id = newID, !vm.selectedChapterIDs.contains(id) {
                        vm.selectedChapterIDs = [id]
                    }
                }
                .onAppear {
                    if let id = vm.selectedChapterID, vm.selectedChapterIDs.isEmpty {
                        vm.selectedChapterIDs = [id]
                    }
                }
            }
        }
        .frame(minWidth: 230, idealWidth: 265, maxWidth: 330)
    }

    private func metadataSection(proj: BookProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    showCoverMenuPopover = true
                } label: {
                    ZStack(alignment: .bottom) {
                        if let data = proj.coverImageData, let nsImg = NSImage(data: data) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.15))
                                .overlay(
                                    VStack(spacing: 4) {
                                        Image(systemName: "book.closed")
                                            .font(.title3)
                                        Text("换封面")
                                            .font(.caption2)
                                    }
                                    .foregroundStyle(.secondary)
                                )
                        }

                        if isCoverHovered || isCoverDropTargeted {
                            Text(isCoverDropTargeted ? "松手更换" : "换封面")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.62))
                        }
                    }
                    .frame(width: 58, height: 80)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(isCoverDropTargeted ? Color.teal : Color.secondary.opacity(0.3), lineWidth: isCoverDropTargeted ? 2 : 1)
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { isCoverHovered = $0 }
                .onDrop(of: [.fileURL, .image], isTargeted: $isCoverDropTargeted) { providers in
                    vm.applyDroppedCoverImage(from: providers)
                }
                .popover(isPresented: $showCoverMenuPopover, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showCoverMenuPopover = false
                            vm.pickCoverImage()
                        } label: {
                            Label("选择本地图片…", systemImage: "photo.on.rectangle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let src = proj.sourcePDFPath, FileManager.default.fileExists(atPath: src) {
                            Button {
                                showCoverMenuPopover = false
                                vm.openPDFCoverPagePicker()
                            } label: {
                                Label("从原 PDF 选页截取…", systemImage: "doc.viewfinder")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Divider()
                            Button {
                                showCoverMenuPopover = false
                                vm.restoreDefaultCover()
                            } label: {
                                Label("恢复默认封面（第 1 页）", systemImage: "arrow.counterclockwise")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(10)
                    .frame(width: 190)
                }
                .help("点击更换封面（支持本地图片、原 PDF 选页、恢复第 1 页），或直接拖拽图片到此")

                VStack(alignment: .leading, spacing: 5) {
                    TextField("书名", text: Binding(
                        get: { vm.project?.title ?? "" },
                        set: { vm.project?.title = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, weight: .semibold))

                    TextField("作者", text: Binding(
                        get: { vm.project?.author ?? "" },
                        set: { vm.project?.author = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))

                    HStack(spacing: 6) {
                        TextField("出版社", text: Binding(
                            get: { vm.project?.publisher ?? "" },
                            set: { vm.project?.publisher = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))

                        Picker("", selection: Binding(
                            get: { vm.project?.language ?? "zh-CN" },
                            set: { vm.project?.language = $0 }
                        )) {
                            Text("简中").tag("zh-CN")
                            Text("繁中").tag("zh-TW")
                            Text("英文").tag("en")
                        }
                        .labelsHidden()
                        .frame(width: 64)
                    }

                    TextField("ISBN（版权页提取）", text: Binding(
                        get: { vm.project?.isbn ?? "" },
                        set: { vm.project?.isbn = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                }
            }

            HStack(spacing: 8) {
                Label("\(proj.totalPages) 页", systemImage: "doc.text")
                if proj.ocrPageCount > 0 {
                    Label("OCR \(proj.ocrPageCount) 页", systemImage: "text.viewfinder")
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text("支持拖拽与 ⌘/⇧ 多选")
                    .font(.caption2)
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func chapterRow(chapter: BookChapter, index: Int, total: Int) -> some View {
        let isPartOfMultiSelect = vm.selectedChapterIDs.count >= 2 && vm.selectedChapterIDs.contains(chapter.id)

        HStack(spacing: 6) {
            if chapter.level > 1 {
                Spacer().frame(width: CGFloat(chapter.level - 1) * 14)
            }
            Image(systemName: chapter.level == 1 ? "book.pages" : "doc.plaintext")
                .font(.caption)
                .foregroundStyle(chapter.level == 1 ? Color.accentColor : Color.secondary)

            if editingChapterID == chapter.id {
                TextField("章节标题", text: vm.chapterTitleBinding(chapterID: chapter.id), onCommit: {
                    editingChapterID = nil
                })
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chapter.title.isEmpty ? "未命名章节" : chapter.title)
                        .font(.system(size: 12, weight: chapter.level == 1 ? .medium : .regular))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("\(chapter.blocks.count) 段")
                        if !chapter.footnotes.isEmpty {
                            Text("· \(chapter.footnotes.count) 注")
                                .foregroundStyle(.blue)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            editingChapterID = chapter.id
        }
        .contextMenu {
            if isPartOfMultiSelect {
                Button("合并所选 \(vm.selectedChapterIDs.count) 章") {
                    vm.batchMergeChapters(ids: vm.selectedChapterIDs)
                }
                Menu("批量设置目录层级") {
                    Button("设为一级 (H1)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 1) }
                    Button("设为二级 (H2)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 2) }
                    Button("设为三级 (H3)") { vm.batchSetChaptersLevel(ids: vm.selectedChapterIDs, level: 3) }
                }
                Divider()
                Button("删除所选 \(vm.selectedChapterIDs.count) 章", role: .destructive) {
                    vm.batchDeleteChapters(ids: vm.selectedChapterIDs)
                }
            } else {
                Button("重命名章节") { editingChapterID = chapter.id }
                Divider()
                Button("提升目录层级 (H\(max(1, chapter.level - 1)))") {
                    vm.adjustChapterLevel(id: chapter.id, delta: -1)
                }
                .disabled(chapter.level <= 1)
                Button("降低目录层级 (H\(min(3, chapter.level + 1)))") {
                    vm.adjustChapterLevel(id: chapter.id, delta: 1)
                }
                .disabled(chapter.level >= 3)
                Divider()
                Button("上移一章") { vm.moveChapter(id: chapter.id, direction: -1) }
                    .disabled(index == 0)
                Button("下移一章") { vm.moveChapter(id: chapter.id, direction: 1) }
                    .disabled(index >= total - 1)
                Button("合并到上一章") { vm.mergeChapterWithPrevious(id: chapter.id) }
                    .disabled(index == 0)
                Divider()
                Button("删除章节", role: .destructive) { vm.deleteChapter(id: chapter.id) }
                    .disabled(total <= 1)
            }
        }
    }
}

// MARK: - Source PDF Page Cover Picker Sheet

struct PDFCoverPagePickerSheet: View {
    @ObservedObject var vm: AppViewModel
    let target: PDFCoverPickerTarget
    @Environment(\.dismiss) private var dismiss

    @State private var pageNumber: Int = 1
    @State private var pageInputText: String = "1"
    @State private var previewImage: NSImage? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("从原 PDF 选页截取封面", systemImage: "doc.viewfinder")
                    .font(.headline)
                Spacer()
                Text("共 \(target.totalPages) 页")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.10))
                    if let img = previewImage {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 184, height: 260)
                            .clipped()
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 184, height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)

                HStack(spacing: 8) {
                    Button("第 1 页") {
                        setPage(1)
                    }
                    .controlSize(.small)
                    .disabled(pageNumber == 1)

                    Button {
                        setPage(pageNumber - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .controlSize(.small)
                    .disabled(pageNumber <= 1)

                    TextField("页码", text: $pageInputText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                        .multilineTextAlignment(.center)
                        .onSubmit { commitPageText() }

                    Text("/ \(target.totalPages)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        setPage(pageNumber + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .controlSize(.small)
                    .disabled(pageNumber >= target.totalPages)
                }
            }
            .padding(18)

            Divider()

            HStack {
                Button("取消", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("设为封面") {
                    commitPageText()
                    vm.applyPDFPageAsCover(pdfPath: target.pdfPath, pageNumber: pageNumber, targetEntryID: target.entryID)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 360)
        .onAppear {
            renderPreview(for: pageNumber)
        }
    }

    private func setPage(_ p: Int) {
        let clamped = max(1, min(target.totalPages, p))
        pageNumber = clamped
        pageInputText = "\(clamped)"
        renderPreview(for: clamped)
    }

    private func commitPageText() {
        if let val = Int(pageInputText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            setPage(val)
        } else {
            pageInputText = "\(pageNumber)"
        }
    }

    private func renderPreview(for p: Int) {
        let path = target.pdfPath
        DispatchQueue.global(qos: .userInitiated).async {
            guard let doc = PDFDocument(url: URL(fileURLWithPath: path)),
                  p >= 1, p <= doc.pageCount,
                  let page = doc.page(at: p - 1),
                  let data = PDFExtractionEngine.renderPageJPEG(page: page, maxWidth: 420, quality: 0.80),
                  let img = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                if self.pageNumber == p {
                    self.previewImage = img
                }
            }
        }
    }
}
