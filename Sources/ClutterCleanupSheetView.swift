import SwiftUI

struct ClutterCleanupSheetView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var scopeWholeBook: Bool = true
    @State private var detectedItems: [ClutterCleaner.DetectedClutterItem] = []
    @State private var selectedCategory: ClutterCleaner.ClutterCategory? = nil

    @State private var customKeyword: String = ""
    @State private var customDeleteWholeBlock: Bool = true
    @State private var customMatchCount: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("扫描书杂乱信息智能清理", systemImage: "sparkles.rectangle.stack")
                    .font(.headline)
                Spacer()
                Picker("扫描范围", selection: $scopeWholeBook) {
                    Text("全书扫描").tag(true)
                    Text("仅当前章").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                .onChange(of: scopeWholeBook) { _, _ in rescan() }

                Button("关闭") { dismiss() }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Section 1: Auto-detected suspicious clutter checklist
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("一、智能检测到的疑似杂乱内容（共 \(filteredItems.count) 项，已勾选 \(selectedCount) 项）")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()

                    Picker("分类筛选", selection: $selectedCategory) {
                        Text("全部分类").tag(ClutterCleaner.ClutterCategory?.none)
                        ForEach(ClutterCleaner.ClutterCategory.allCases) { cat in
                            Text(cat.rawValue).tag(ClutterCleaner.ClutterCategory?.some(cat))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 128)
                    .controlSize(.small)

                    Button("全选") { setSelectionForFiltered(true) }
                        .controlSize(.small)
                    Button("全不选") { setSelectionForFiltered(false) }
                        .controlSize(.small)
                }

                if filteredItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                        Text("当前范围内未检测到明显的扫描水印、页码残留或 OCR 乱码碎片。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    List {
                        ForEach(filteredIndices, id: \.self) { idx in
                            let item = detectedItems[idx]
                            HStack(alignment: .top, spacing: 8) {
                                Toggle("", isOn: $detectedItems[idx].isSelected)
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.category.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(badgeColor(for: item.category).opacity(0.15))
                                            .foregroundStyle(badgeColor(for: item.category))
                                            .clipShape(Capsule())

                                        Text("P.\(item.sourcePage)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)

                                        Text(item.chapterTitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)

                                        Spacer()

                                        Text(item.reason)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Text(item.text)
                                        .font(.system(size: 12))
                                        .lineLimit(2)
                                        .foregroundStyle(.primary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(minHeight: 220, maxHeight: 270)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                }

                HStack {
                    Text("提示：删除后如误删，可随时点击工作台顶部「撤回」按钮（⌘Z）一键恢复。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let toDelete = detectedItems.filter(\.isSelected)
                        vm.applyClutterDeletion(items: toDelete)
                        rescan()
                    } label: {
                        Label("删除已勾选的 \(selectedCount) 项", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(selectedCount == 0)
                }
            }
            .padding(14)

            Divider()

            // Section 2: Custom Keyword Batch Cleanup
            VStack(alignment: .leading, spacing: 8) {
                Text("二、自定义关键词批量清理（针对某本书特有的水印、馆藏章或页眉文字）")
                    .font(.system(size: 12, weight: .semibold))

                HStack(spacing: 8) {
                    TextField("输入要清理的关键词（例如：某某大学图书馆藏 / 扫描自影印本）", text: $customKeyword)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: customKeyword) { _, _ in updateCustomMatchCount() }

                    Picker("", selection: $customDeleteWholeBlock) {
                        Text("删除包含该词的整段").tag(true)
                        Text("仅剔除该关键词文字").tag(false)
                    }
                    .labelsHidden()
                    .frame(width: 158)

                    Button("执行清理 (\(customMatchCount) 处)") {
                        vm.batchCleanByCustomKeyword(
                            keyword: customKeyword,
                            deleteWholeBlock: customDeleteWholeBlock,
                            onlyCurrentChapter: !scopeWholeBook
                        )
                        customKeyword = ""
                        customMatchCount = 0
                        rescan()
                    }
                    .buttonStyle(.bordered)
                    .disabled(customKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || customMatchCount == 0)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        }
        .frame(width: 720, height: 550)
        .onAppear {
            rescan()
        }
    }

    private var filteredIndices: [Int] {
        detectedItems.indices.filter { idx in
            guard let cat = selectedCategory else { return true }
            return detectedItems[idx].category == cat
        }
    }

    private var filteredItems: [ClutterCleaner.DetectedClutterItem] {
        filteredIndices.map { detectedItems[$0] }
    }

    private var selectedCount: Int {
        detectedItems.filter(\.isSelected).count
    }

    private func setSelectionForFiltered(_ selected: Bool) {
        for idx in filteredIndices {
            detectedItems[idx].isSelected = selected
        }
    }

    private func rescan() {
        guard let project = vm.project else {
            detectedItems = []
            return
        }
        let targetChapter = scopeWholeBook ? nil : vm.selectedChapterID
        detectedItems = ClutterCleaner.scanProject(project, onlyChapterID: targetChapter)
        updateCustomMatchCount()
    }

    private func updateCustomMatchCount() {
        let kw = customKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty, let project = vm.project else {
            customMatchCount = 0
            return
        }
        let chapters = scopeWholeBook ? project.chapters : project.chapters.filter { $0.id == vm.selectedChapterID }
        var count = 0
        for ch in chapters {
            for b in ch.blocks where b.text.localizedCaseInsensitiveContains(kw) {
                count += 1
            }
        }
        customMatchCount = count
    }

    private func badgeColor(for cat: ClutterCleaner.ClutterCategory) -> Color {
        switch cat {
        case .watermark: return .red
        case .pageNoise: return .orange
        case .ocrGarbage: return .purple
        case .symbolLine: return .brown
        case .repeatedShort: return .blue
        }
    }
}
