import SwiftUI

struct GlobalSearchHit: Identifiable {
    let id = UUID()
    let chapterID: UUID
    let chapterTitle: String
    let blockID: UUID?
    let page: Int?
    let isFootnote: Bool
    let isTitle: Bool
    let snippet: String
    let occurrences: Int
}

struct GlobalFindReplaceSheetView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var findText: String = ""
    @State private var replaceText: String = ""
    @State private var caseInsensitive: Bool = true
    @State private var useRegex: Bool = false
    @State private var includeFootnotes: Bool = true
    @State private var includeChapterTitles: Bool = false
    @State private var onlyCurrentChapter: Bool = false
    @State private var statusNote: String? = nil

    private var hits: [GlobalSearchHit] {
        guard let proj = vm.project else { return [] }
        let query = findText
        guard !query.isEmpty else { return [] }

        var results: [GlobalSearchHit] = []
        let targetChapters = onlyCurrentChapter
            ? proj.chapters.filter { $0.id == vm.selectedChapterID }
            : proj.chapters

        let regex: NSRegularExpression? = useRegex
            ? (try? NSRegularExpression(pattern: query, options: caseInsensitive ? [.caseInsensitive] : []))
            : nil
        if useRegex && regex == nil { return [] }

        func countMatches(in text: String) -> Int {
            if let rx = regex {
                return rx.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            }
            var count = 0
            var searchRange = text.startIndex..<text.endIndex
            let opts: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
            while let r = text.range(of: query, options: opts, range: searchRange) {
                count += 1
                searchRange = r.upperBound..<text.endIndex
            }
            return count
        }

        for ch in targetChapters {
            if includeChapterTitles {
                let c = countMatches(in: ch.title)
                if c > 0 {
                    results.append(GlobalSearchHit(
                        chapterID: ch.id, chapterTitle: ch.title, blockID: ch.blocks.first?.id,
                        page: ch.blocks.first?.sourcePage, isFootnote: false, isTitle: true,
                        snippet: "【章标题】\(ch.title)", occurrences: c
                    ))
                }
            }
            for blk in ch.blocks where blk.kind != .image && blk.kind != .divider {
                let c = countMatches(in: blk.text)
                if c > 0 {
                    results.append(GlobalSearchHit(
                        chapterID: ch.id, chapterTitle: ch.title, blockID: blk.id,
                        page: blk.sourcePage, isFootnote: false, isTitle: false,
                        snippet: String(blk.text.prefix(90)), occurrences: c
                    ))
                }
            }
            if includeFootnotes {
                for fn in ch.footnotes {
                    let c = countMatches(in: fn.text)
                    if c > 0 {
                        results.append(GlobalSearchHit(
                            chapterID: ch.id, chapterTitle: ch.title, blockID: nil,
                            page: nil, isFootnote: true, isTitle: false,
                            snippet: "【脚注 \(fn.marker)】\(String(fn.text.prefix(80)))", occurrences: c
                        ))
                    }
                }
            }
        }
        return results
    }

    private var totalOccurrences: Int {
        hits.reduce(0) { $0 + $1.occurrences }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("全书查找与批量替换", systemImage: "magnifyingglass.circle")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("查找")
                        .font(.caption)
                        .frame(width: 36, alignment: .leading)
                    TextField("输入要查找的词或 OCR 错字…", text: $findText)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 8) {
                    Text("替换")
                        .font(.caption)
                        .frame(width: 36, alignment: .leading)
                    TextField("输入替换内容（留空表示批量删除）", text: $replaceText)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 14) {
                    Toggle("忽略大小写", isOn: $caseInsensitive)
                    Toggle("正则模式", isOn: $useRegex)
                    Toggle("含脚注", isOn: $includeFootnotes)
                    Toggle("含章标题", isOn: $includeChapterTitles)
                    Toggle("仅当前章", isOn: $onlyCurrentChapter)
                    Spacer()
                }
                .font(.caption)
                .toggleStyle(.checkbox)

                HStack(spacing: 10) {
                    if !findText.isEmpty {
                        Text("匹配 \(totalOccurrences) 处（分布在 \(hits.count) 个条目）")
                            .font(.caption)
                            .foregroundStyle(totalOccurrences > 0 ? .blue : .secondary)
                    } else if let note = statusNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("支持一键批量替换全书错字，替换前自动记录 ⌘Z 撤回点。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        let count = vm.batchFindAndReplace(
                            find: findText,
                            replace: replaceText,
                            caseInsensitive: caseInsensitive,
                            useRegex: useRegex,
                            includeFootnotes: includeFootnotes,
                            includeChapterTitles: includeChapterTitles,
                            onlyCurrentChapter: onlyCurrentChapter
                        )
                        statusNote = count > 0
                            ? "已完成替换：共替换 \(count) 处（支持 ⌘Z 撤回）。"
                            : "未找到可替换的内容。"
                    } label: {
                        Label(onlyCurrentChapter ? "替换当前章 (\(totalOccurrences))" : "全书一键替换 (\(totalOccurrences))", systemImage: "arrow.2.squarepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(findText.isEmpty || totalOccurrences == 0)
                }
            }
            .padding(14)

            Divider()

            if hits.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(findText.isEmpty ? "输入关键词查看全书匹配位置" : "没有找到匹配项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(hits) { hit in
                    Button {
                        vm.selectedChapterID = hit.chapterID
                        vm.selectedChapterIDs = [hit.chapterID]
                        if let bid = hit.blockID { vm.selectedBlockID = bid }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(hit.chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                if let p = hit.page {
                                    Text("P.\(p)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(hit.occurrences) 处")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.12))
                                    .foregroundStyle(.blue)
                                    .clipShape(Capsule())
                            }
                            Text(hit.snippet)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 620, height: 500)
    }
}
