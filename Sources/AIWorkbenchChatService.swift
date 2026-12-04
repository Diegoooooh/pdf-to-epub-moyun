import Foundation

enum AIChatScope: String, CaseIterable, Identifiable {
    case selectedBlock = "选段"
    case currentChapter = "当前章"
    case bookStructure = "全书目录"
    case wholeBookText = "全书正文"

    var id: String { rawValue }
}

struct AIChatMessage: Identifiable, Equatable {
    enum Role {
        case user
        case assistant
        case error
    }
    let id: UUID = UUID()
    let role: Role
    let scopeLabel: String
    let text: String
    let timestamp: Date = Date()
}

extension GeminiAIService {

    // MARK: - Data Models for Smart AI Workbench Commands

    struct SingleBlockInstructionResult: Decodable {
        let reply: String?
        let action: String? // "update" | "delete" | "convertToFootnote" | "none"
        let kind: String?
        let text: String?
    }

    struct BookStructurePlan: Decodable {
        struct MetadataPatch: Decodable {
            let title: String?
            let author: String?
            let publisher: String?
            let isbn: String?
        }
        struct RenameChapter: Decodable {
            let chapterIndex: Int // 1-based
            let title: String
        }
        struct SetLevel: Decodable {
            let chapterIndex: Int // 1-based
            let level: Int // 1, 2, 3
        }
        struct SplitChapterAt: Decodable {
            let chapterIndex: Int // 1-based
            let blockIndex: Int   // 1-based inside chapter
            let newTitle: String?
            let level: Int?
        }
        struct BlockTarget: Decodable {
            let chapterIndex: Int // 1-based
            let blockIndex: Int   // 1-based
            let kind: String?
        }

        let reply: String?
        let metadata: MetadataPatch?
        let renameChapters: [RenameChapter]?
        let setLevels: [SetLevel]?
        let deleteChapters: [Int]?         // 1-based chapter indices
        let mergeIntoPrevious: [Int]?      // 1-based chapter indices to merge into (idx - 1)
        let reorderChapters: [Int]?        // 1-based permutation of surviving chapter indices
        let splitChapterAt: [SplitChapterAt]?
        let deleteBlocks: [BlockTarget]?
        let setBlockKinds: [BlockTarget]?
    }

    private struct CustomDiffWithReply: Decodable {
        let reply: String?
        let renameChapter: String?
        let setChapterLevel: Int?
        let splitAtBlocks: [SplitSpec]?
        let delete: [Int]?
        let merges: [[Int]]?
        let chapters: [BatchDiffResult.ChapterMark]?
        let headings: [BatchDiffResult.HeadingMark]?
        let quotes: [Int]?
        let letters: [Int]?
        let captions: [Int]?
        let fixes: [BatchDiffResult.TextFix]?
        let footnotes: [BatchDiffResult.FootnotePatch]?

        struct SplitSpec: Decodable {
            let blockId: Int
            let title: String?
            let level: Int?
        }

        func asBatchDiff() -> BatchDiffResult {
            var d = BatchDiffResult()
            d.delete = delete ?? []
            d.merges = merges ?? []
            d.chapters = chapters ?? []
            d.headings = headings ?? []
            d.quotes = quotes ?? []
            d.letters = letters ?? []
            d.captions = captions ?? []
            d.fixes = fixes ?? []
            d.footnotes = footnotes ?? []
            return d
        }
    }

    /// Detect if a user's instruction is fundamentally about TOC / whole-book structure
    static func isBookStructureInstruction(_ instruction: String) -> Bool {
        let keywords = [
            "目录", "整本书", "全书结构", "章节结构", "分章", "拆章", "合并章", "删章", "删除空章",
            "层级", "一级目录", "二级目录", "三级目录", "章节标题", "重命名章", "调整顺序", "书名", "出版社", "作者", "ISBN"
        ]
        return keywords.contains { instruction.localizedCaseInsensitiveContains($0) }
    }

    // MARK: - Path A: Global Book TOC & Structure Restructuring (1 Single Fast Call, 3–6 Seconds!)

    static func runBookStructureInstruction(
        project: BookProject,
        instruction: String,
        recentHistory: [AIChatMessage],
        config: GeminiAPIConfig
    ) async throws -> (updatedProject: BookProject, summary: String, usage: AITokenUsage) {
        guard config.hasTextKey else {
            throw AIError.missingAPIKey(config.provider.shortName)
        }

        // Build a compact, crystal-clear bird's-eye structural map of the ENTIRE book (~800-2000 tokens!)
        var mapLines: [String] = []
        mapLines.append("书名：\(project.title) | 作者：\(project.author) | 出版社：\(project.publisher.isEmpty ? "未填" : project.publisher) | ISBN：\(project.isbn.isEmpty ? "未填" : project.isbn)")
        mapLines.append("共 \(project.chapters.count) 章：")

        for (cIdx, ch) in project.chapters.enumerated() {
            let cNum = cIdx + 1
            let charCount = ch.blocks.reduce(0) { $0 + $1.text.count }
            let firstText = ch.blocks.first(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.text.prefix(40) ?? "（空）"
            mapLines.append("[C\(cNum)] (L\(ch.level)) 「\(ch.title)」 | \(ch.blocks.count)块 \(charCount)字 \(ch.footnotes.count)注 | 首段：\(firstText)")

            // Include candidate heading / split-point blocks inside this chapter (headings + short lines <= 42 chars)
            var headingCandidates: [String] = []
            for (bIdx, blk) in ch.blocks.enumerated() {
                guard blk.kind != .image && blk.kind != .table && blk.kind != .divider else { continue }
                let t = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                let isHeading = (blk.kind == .heading1 || blk.kind == .heading2 || blk.kind == .heading3)
                let looksLikeTitle = t.count <= 40 && (
                    PDFExtractionEngine.matchesLevel1Heading(t)
                    || PDFExtractionEngine.matchesLevel2Heading(t)
                    || t.range(of: #"^(第[一二三四五六七八九十百\d]+[卷编部篇章节回]|序|前言|自序|导论|引言|结语|后记|附录|参考文献|Chapter|\d+[\.、]|[一二三四五六七八九十]+、|（[一二三四五六七八九十]+）)"#, options: [.regularExpression, .caseInsensitive]) != nil
                )
                if isHeading || looksLikeTitle {
                    headingCandidates.append("  - [C\(cNum):B\(bIdx + 1)] (\(blk.kind.shortLabel)) \(t.prefix(48))")
                    if headingCandidates.count >= 18 { break }
                }
            }
            mapLines.append(contentsOf: headingCandidates)
        }

        let historyContext = formatRecentHistory(recentHistory)
        let sysPrompt = """
        你是专业中文图书总编与 EPUB 目录架构师。你能俯瞰整本书的完整目录与章内候选标题，请严格按用户指令输出单个合法 JSON 操作计划来精准调整全书结构。
        JSON Schema（省略无需执行的字段）：
        {
          "reply": "清晰说明你对目录和全书结构做了哪些具体调整",
          "metadata": {"title": "书名", "author": "作者", "publisher": "出版社", "isbn": "ISBN"},
          "renameChapters": [{"chapterIndex": 1, "title": "新章标题"}],
          "setLevels": [{"chapterIndex": 2, "level": 2}],
          "deleteChapters": [1],
          "mergeIntoPrevious": [4, 5],
          "splitChapterAt": [{"chapterIndex": 3, "blockIndex": 15, "newTitle": "新章标题", "level": 1}],
          "reorderChapters": [1, 2, 3],
          "deleteBlocks": [{"chapterIndex": 1, "blockIndex": 2}],
          "setBlockKinds": [{"chapterIndex": 2, "blockIndex": 5, "kind": "heading2|heading3|kaitiQuote|paragraph"}]
        }
        规则：
        - chapterIndex 与 blockIndex 均为 1-based，严格对应输入中的 [C编号] 与 [C编号:B编号]。
        - 拆分章节（splitChapterAt）时，可把一章内未分出的「第一章/第二章/一、/二、」等直接拆成独立章或二级子章（level 1=篇/章，level 2=节，level 3=小节）。
        - 合并碎片章（mergeIntoPrevious）会把该章内容并入上一章并保留原章名为二级标题。
        - 严禁把正文内容删空；若仅调整层级、重命名、拆分或合并，请一次性全部列出到位，不要遗漏。
        """

        let userPrompt = """
        \(historyContext.isEmpty ? "" : "近期对话：\n\(historyContext)\n\n")全书结构图谱：
        \(mapLines.joined(separator: "\n"))

        用户修改要求：
        \(instruction)
        """

        let (raw, usage) = try await callLLMWithRetry(
            config: config,
            systemPrompt: sysPrompt,
            userPrompt: userPrompt,
            expectJSON: true,
            timeoutSeconds: 180
        )

        let plan = try decodeJSON(BookStructurePlan.self, from: raw)
        let (updatedProject, opsSummary) = applyBookStructurePlan(plan, to: project)
        let replyText = (plan.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? "\(plan.reply!)（\(opsSummary)）"
            : opsSummary
        return (updatedProject, replyText, usage)
    }

    private static func applyBookStructurePlan(_ plan: BookStructurePlan, to original: BookProject) -> (BookProject, String) {
        var proj = original
        var changes: [String] = []

        // 1. Metadata updates
        if let meta = plan.metadata {
            var metaChanged = false
            if let t = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t != proj.title { proj.title = t; metaChanged = true }
            if let a = meta.author?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty, a != proj.author { proj.author = a; metaChanged = true }
            if let p = meta.publisher?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty, p != proj.publisher { proj.publisher = p; metaChanged = true }
            if let i = meta.isbn?.trimmingCharacters(in: .whitespacesAndNewlines), !i.isEmpty, i != proj.isbn { proj.isbn = i; metaChanged = true }
            if metaChanged { changes.append("更新元数据") }
        }

        // Tag original chapters by 1-based original index so all operations compose deterministically!
        struct TaggedChapter {
            let origIdx: Int
            var chapter: BookChapter
            var deleted: Bool = false
            var mergePrev: Bool = false
        }
        var tagged = proj.chapters.enumerated().map { TaggedChapter(origIdx: $0.offset + 1, chapter: $0.element) }

        // 2. Rename chapters
        var renamedCount = 0
        for item in (plan.renameChapters ?? []) {
            let i = item.chapterIndex - 1
            let newTitle = TextFidelityEngine.cleanHeading(item.title).cleaned
            if i >= 0 && i < tagged.count && !newTitle.isEmpty {
                tagged[i].chapter.title = newTitle
                renamedCount += 1
            }
        }
        if renamedCount > 0 { changes.append("重命名 \(renamedCount) 章") }

        // 3. Set chapter levels
        var leveledCount = 0
        for item in (plan.setLevels ?? []) {
            let i = item.chapterIndex - 1
            if i >= 0 && i < tagged.count {
                tagged[i].chapter.level = max(1, min(3, item.level))
                leveledCount += 1
            }
        }
        if leveledCount > 0 { changes.append("调整层级 \(leveledCount) 章") }

        // 4. Block-level kind changes & deletions (before splits)
        var blockKindCount = 0
        for item in (plan.setBlockKinds ?? []) {
            let ci = item.chapterIndex - 1
            let bi = item.blockIndex - 1
            if ci >= 0 && ci < tagged.count && bi >= 0 && bi < tagged[ci].chapter.blocks.count,
               let k = mapBlockKindString(item.kind) {
                tagged[ci].chapter.blocks[bi].kind = k
                blockKindCount += 1
            }
        }
        if blockKindCount > 0 { changes.append("调整段样式 \(blockKindCount) 处") }

        var blockDelMap: [Int: Set<Int>] = [:]
        for item in (plan.deleteBlocks ?? []) {
            blockDelMap[item.chapterIndex - 1, default: []].insert(item.blockIndex - 1)
        }
        var deletedBlocksCount = 0
        for (ci, delSet) in blockDelMap where ci >= 0 && ci < tagged.count {
            let before = tagged[ci].chapter.blocks.count
            tagged[ci].chapter.blocks = tagged[ci].chapter.blocks.enumerated()
                .filter { !delSet.contains($0.offset) }
                .map(\.element)
            deletedBlocksCount += (before - tagged[ci].chapter.blocks.count)
        }
        if deletedBlocksCount > 0 { changes.append("删除杂乱段 \(deletedBlocksCount) 处") }

        // 5. Mark deletions & merges
        for delIdx in (plan.deleteChapters ?? []) {
            let i = delIdx - 1
            if i >= 0 && i < tagged.count { tagged[i].deleted = true }
        }
        for mergeIdx in (plan.mergeIntoPrevious ?? []) {
            let i = mergeIdx - 1
            if i > 0 && i < tagged.count && !tagged[i].deleted { tagged[i].mergePrev = true }
        }

        // 6. Execute splits (grouped by chapter, sorted descending by blockIndex so indices stay valid!)
        var splitsByChapter: [Int: [BookStructurePlan.SplitChapterAt]] = [:]
        for sp in (plan.splitChapterAt ?? []) {
            splitsByChapter[sp.chapterIndex - 1, default: []].append(sp)
        }

        var rebuilt: [BookChapter] = []
        var splitCount = 0
        var mergedCount = 0
        var deletedChCount = 0

        for (ci, item) in tagged.enumerated() {
            if item.deleted {
                deletedChCount += 1
                continue
            }
            if item.mergePrev, !rebuilt.isEmpty {
                var target = rebuilt.removeLast()
                let headingBlk = ContentBlock(
                    kind: .heading2,
                    text: item.chapter.title,
                    sourcePage: item.chapter.blocks.first?.sourcePage ?? 1,
                    autoTagNote: "合并章节"
                )
                target.blocks.append(headingBlk)
                target.blocks.append(contentsOf: item.chapter.blocks)
                target.footnotes.append(contentsOf: item.chapter.footnotes)
                rebuilt.append(target)
                mergedCount += 1
                continue
            }

            if let chapterSplits = splitsByChapter[ci], !chapterSplits.isEmpty {
                // Sort ascending & deduplicate block indices
                let sortedSplits = chapterSplits
                    .filter { $0.blockIndex >= 1 && $0.blockIndex <= item.chapter.blocks.count }
                    .sorted { $0.blockIndex < $1.blockIndex }
                var uniqueSplits: [BookStructurePlan.SplitChapterAt] = []
                for sp in sortedSplits where uniqueSplits.last?.blockIndex != sp.blockIndex {
                    uniqueSplits.append(sp)
                }

                if uniqueSplits.isEmpty {
                    rebuilt.append(item.chapter)
                } else {
                    var cursor = 0
                    var firstSeg = true
                    for (sIdx, sp) in uniqueSplits.enumerated() {
                        let cut = sp.blockIndex - 1
                        if firstSeg {
                            firstSeg = false
                            let headBlocks = Array(item.chapter.blocks[0..<cut])
                            if !headBlocks.isEmpty || !item.chapter.footnotes.isEmpty {
                                rebuilt.append(BookChapter(
                                    title: item.chapter.title,
                                    level: item.chapter.level,
                                    blocks: headBlocks,
                                    footnotes: item.chapter.footnotes
                                ))
                            }
                        }
                        let nextCut = (sIdx + 1 < uniqueSplits.count) ? (uniqueSplits[sIdx + 1].blockIndex - 1) : item.chapter.blocks.count
                        let splitBlk = item.chapter.blocks[cut]
                        let resolvedTitle = (sp.newTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                            ? TextFidelityEngine.cleanHeading(sp.newTitle!).cleaned
                            : TextFidelityEngine.cleanHeading(splitBlk.text).cleaned
                        let bodyStart = (splitBlk.text.count < 48 || splitBlk.kind == .heading1 || splitBlk.kind == .heading2 || splitBlk.kind == .heading3) ? min(nextCut, cut + 1) : cut
                        let segBlocks = Array(item.chapter.blocks[bodyStart..<nextCut])
                        rebuilt.append(BookChapter(
                            title: resolvedTitle.isEmpty ? "新章节" : resolvedTitle,
                            level: max(1, min(3, sp.level ?? item.chapter.level)),
                            blocks: segBlocks,
                            footnotes: []
                        ))
                        splitCount += 1
                        cursor = nextCut
                    }
                    _ = cursor
                }
            } else {
                rebuilt.append(item.chapter)
            }
        }

        if deletedChCount > 0 { changes.append("删章 \(deletedChCount) 个") }
        if mergedCount > 0 { changes.append("合并 \(mergedCount) 章") }
        if splitCount > 0 { changes.append("新拆出 \(splitCount) 章") }

        // 7. Optional chapter reordering (only if valid permutation of surviving count)
        if let order = plan.reorderChapters, order.count == rebuilt.count {
            let zeroBased = order.map { $0 - 1 }
            if Set(zeroBased) == Set(0..<rebuilt.count) {
                rebuilt = zeroBased.map { rebuilt[$0] }
                changes.append("重排目录顺序")
            }
        }

        if !rebuilt.isEmpty {
            proj.chapters = rebuilt
        }

        let summary = changes.isEmpty ? "已检查全书目录，无需改动" : changes.joined(separator: "、")
        return (proj, summary)
    }

    // MARK: - Path B: Single Selected Block Custom Instruction (1–2s Ultra-Fast)

    static func runSingleBlockInstruction(
        block: ContentBlock,
        instruction: String,
        recentHistory: [AIChatMessage],
        config: GeminiAPIConfig
    ) async throws -> (result: SingleBlockInstructionResult, usage: AITokenUsage) {
        guard config.hasTextKey else {
            throw AIError.missingAPIKey(config.provider.shortName)
        }
        let sysPrompt = """
        你是中文电子书精排助手。请严格按用户指令修改给定的单个段落，输出单个合法 JSON 对象：
        {"reply":"一句话说明修改","action":"update|delete|convertToFootnote|none","kind":"paragraph|heading1|heading2|heading3|kaitiQuote|kaitiLetter|caption","text":"修改后文本"}
        规则：保留 [[fn:编号]]，严禁输出 LaTeX $ 符号。
        """
        let hist = formatRecentHistory(recentHistory)
        let userPrompt = """
        \(hist.isEmpty ? "" : "近期对话：\n\(hist)\n\n")当前段落类型：\(block.kind.rawValue)
        当前段落原文：
        \(block.text)

        用户修改要求：
        \(instruction)
        """

        let (raw, usage) = try await callLLMWithRetry(
            config: config,
            systemPrompt: sysPrompt,
            userPrompt: userPrompt,
            expectJSON: true,
            timeoutSeconds: 90
        )

        let decoded = try decodeJSON(SingleBlockInstructionResult.self, from: raw)
        return (decoded, usage)
    }

    // MARK: - Path C: Concurrent Fast Chapter Instruction (Supports Style/Text Edits + In-Chapter Splits/Rename!)

    struct ChapterInstructionOutcome {
        let resultingChapters: [BookChapter] // 1 chapter normally, or >1 if user asked to split this chapter!
        let summary: String
        let usage: AITokenUsage
    }

    static func runCustomChapterInstruction(
        chapter: BookChapter,
        instruction: String,
        recentHistory: [AIChatMessage],
        config: GeminiAPIConfig,
        onProgress: @escaping (String) -> Void
    ) async throws -> ChapterInstructionOutcome {
        guard config.hasTextKey else {
            throw AIError.missingAPIKey(config.provider.shortName)
        }

        let sysPrompt = """
        你是中文学术电子书精排助手。请严格按 <user_instruction> 修改 <target_chunk> 中带编号段落（[1]、[2]...），输出单个合法 JSON 对象：
        {
          "reply": "一句话概括执行的修改",
          "renameChapter": "若用户要求修改本章标题则填写，否则省略",
          "setChapterLevel": 1,
          "splitAtBlocks": [{"blockId": 编号, "title": "拆出新章标题", "level": 1}],
          "delete": [需删除的段落编号],
          "merges": [[需合并的连续段落编号]],
          "headings": [{"id": 编号, "level": 2}],
          "quotes": [需标为楷体引文的编号],
          "letters": [需标为楷体信件的编号],
          "captions": [需标为图注表注的编号],
          "fixes": [{"id": 编号, "text": "修改后的完整文本"}],
          "footnotes": [{"marker":"1","text":"注释正文","refBlockId":正文段编号,"sourceBlockId":注释段编号}]
        }
        规则：仅输出需要改动的项，未涉及段落不要输出到 fixes；严禁输出 LaTeX $ 符号。
        """

        enum Seg {
            case anchor(ContentBlock)
            case textBatch(batchIdx: Int, blocks: [ContentBlock])
        }
        var segments: [Seg] = []
        var cur: [ContentBlock] = []
        var curChars = 0
        var nextBatchIdx = 0
        func flush() {
            if !cur.isEmpty {
                nextBatchIdx += 1
                segments.append(.textBatch(batchIdx: nextBatchIdx, blocks: cur))
                cur = []
                curChars = 0
            }
        }
        for blk in chapter.blocks {
            if blk.kind == .image || blk.kind == .table || blk.kind == .divider {
                flush()
                segments.append(.anchor(blk))
            } else {
                // Larger 6000-char batches -> fewer roundtrips & much faster!
                if curChars > 0 && (curChars + blk.text.count > 6000 || cur.count >= 65) {
                    flush()
                }
                cur.append(blk)
                curChars += blk.text.count
            }
        }
        flush()

        let textBatches: [(Int, [ContentBlock])] = segments.compactMap {
            if case .textBatch(let idx, let blks) = $0 { return (idx, blks) }
            return nil
        }
        let totalBatches = max(1, textBatches.count)
        let concurrency = max(1, min(5, config.concurrencyLimit))
        let hist = formatRecentHistory(recentHistory)
        let chTitle = chapter.title

        // Execute all batches CONCURRENTLY (3-5x faster!)
        var resultsByBatch: [Int: (CustomDiffWithReply, AITokenUsage)] = [:]
        var completedCount = 0

        try await withThrowingTaskGroup(of: (Int, CustomDiffWithReply, AITokenUsage).self) { group in
            var cursor = 0
            let initial = min(concurrency, textBatches.count)

            func enqueue(_ item: (Int, [ContentBlock])) {
                let (bIdx, batchBlocks) = item
                group.addTask {
                    let numbered = batchBlocks.enumerated().map { "[\($0 + 1)] (\($1.kind.shortLabel)) \($1.text)" }.joined(separator: "\n")
                    let userPrompt = """
                    \(hist.isEmpty ? "" : "近期对话：\n\(hist)\n\n")当前章节：「\(chTitle)」（第 \(bIdx)/\(totalBatches) 批）
                    <user_instruction>
                    \(instruction)
                    </user_instruction>

                    <target_chunk>
                    \(numbered)
                    </target_chunk>
                    """
                    let (raw, u) = try await callLLMWithRetry(
                        config: config,
                        systemPrompt: sysPrompt,
                        userPrompt: userPrompt,
                        expectJSON: true,
                        timeoutSeconds: 180
                    )
                    let parsed = try decodeJSON(CustomDiffWithReply.self, from: raw)
                    return (bIdx, parsed, u)
                }
            }

            for _ in 0..<initial {
                enqueue(textBatches[cursor])
                cursor += 1
            }

            while let (bIdx, parsed, u) = try await group.next() {
                resultsByBatch[bIdx] = (parsed, u)
                completedCount += 1
                onProgress("并发执行中 \(completedCount)/\(totalBatches) 批...")
                if cursor < textBatches.count {
                    enqueue(textBatches[cursor])
                    cursor += 1
                }
            }
        }

        // Reassemble in exact reading order
        var outBlocks: [ContentBlock] = []
        var fnPool: [String: String] = [:]
        for fn in chapter.footnotes { fnPool["orig_\(fn.marker)"] = fn.text }
        var totalUsage = AITokenUsage()
        var replies: [String] = []
        var newChapterTitle = chapter.title
        var newChapterLevel = chapter.level
        var splitPositions: [(blockPos: Int, title: String, level: Int)] = []
        var statsFixes = 0, statsDeleted = 0, statsKaiti = 0, statsMerges = 0, statsHeadings = 0, statsFns = 0

        for seg in segments {
            switch seg {
            case .anchor(let a):
                outBlocks.append(a)
            case .textBatch(let bIdx, let batchBlocks):
                guard let (parsed, u) = resultsByBatch[bIdx] else {
                    outBlocks.append(contentsOf: batchBlocks)
                    continue
                }
                totalUsage.promptTokens += u.promptTokens
                totalUsage.cacheHitTokens += u.cacheHitTokens
                totalUsage.completionTokens += u.completionTokens
                if let r = parsed.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty { replies.append(r) }
                if let rn = parsed.renameChapter?.trimmingCharacters(in: .whitespacesAndNewlines), !rn.isEmpty {
                    newChapterTitle = TextFidelityEngine.cleanHeading(rn).cleaned
                }
                if let lvl = parsed.setChapterLevel, (1...3).contains(lvl) {
                    newChapterLevel = lvl
                }

                let diff = parsed.asBatchDiff()
                statsFixes += diff.fixes.count
                statsDeleted += diff.delete.count
                statsKaiti += diff.quotes.count + diff.letters.count
                statsMerges += diff.merges.count
                statsHeadings += diff.headings.count
                statsFns += diff.footnotes.count

                let baseOffset = outBlocks.count
                let applied = applyCustomInstructionDiff(
                    originalBlocks: batchBlocks,
                    diff: diff,
                    batchIndex: bIdx,
                    providerShortName: config.provider.shortName
                )
                for sp in (parsed.splitAtBlocks ?? []) {
                    let mappedPos = baseOffset + max(0, min(applied.blocks.count - 1, sp.blockId - 1))
                    if mappedPos >= 0 && mappedPos < baseOffset + applied.blocks.count {
                        let t = (sp.title?.isEmpty == false ? sp.title! : applied.blocks[mappedPos - baseOffset].text)
                        splitPositions.append((mappedPos, TextFidelityEngine.cleanHeading(t).cleaned, max(1, min(3, sp.level ?? newChapterLevel))))
                    }
                }
                outBlocks.append(contentsOf: applied.blocks)
                for (k, v) in applied.footnotes { fnPool[k] = v }
            }
        }

        let (normBlocks, normFns) = renumberChapterFootnotes(blocks: outBlocks, footnotePool: fnPool)

        // Apply any in-chapter splits requested by user
        var finalChapters: [BookChapter] = []
        let sortedSplits = splitPositions.sorted { $0.blockPos < $1.blockPos }
        if sortedSplits.isEmpty {
            finalChapters = [BookChapter(id: chapter.id, title: newChapterTitle, level: newChapterLevel, blocks: normBlocks, footnotes: normFns)]
        } else {
            var uniqueSplits: [(blockPos: Int, title: String, level: Int)] = []
            for sp in sortedSplits where uniqueSplits.last?.blockPos != sp.blockPos {
                uniqueSplits.append(sp)
            }
            let firstCut = uniqueSplits[0].blockPos
            if firstCut > 0 {
                finalChapters.append(BookChapter(id: chapter.id, title: newChapterTitle, level: newChapterLevel, blocks: Array(normBlocks[0..<firstCut]), footnotes: normFns))
            }
            for (i, sp) in uniqueSplits.enumerated() {
                let endPos = (i + 1 < uniqueSplits.count) ? uniqueSplits[i + 1].blockPos : normBlocks.count
                let blk = normBlocks[sp.blockPos]
                let bodyStart = (blk.text.count < 48 || blk.kind == .heading1 || blk.kind == .heading2 || blk.kind == .heading3) ? min(endPos, sp.blockPos + 1) : sp.blockPos
                finalChapters.append(BookChapter(title: sp.title.isEmpty ? "新章节" : sp.title, level: sp.level, blocks: Array(normBlocks[bodyStart..<endPos]), footnotes: (i == 0 && firstCut == 0) ? normFns : []))
            }
        }

        var parts: [String] = []
        if newChapterTitle != chapter.title { parts.append("改章名") }
        if finalChapters.count > 1 { parts.append("拆分为 \(finalChapters.count) 章") }
        if statsFixes > 0 { parts.append("改文字 \(statsFixes) 段") }
        if statsKaiti > 0 { parts.append("标楷体 \(statsKaiti) 段") }
        if statsHeadings > 0 { parts.append("标标题 \(statsHeadings) 处") }
        if statsMerges > 0 { parts.append("合并 \(statsMerges) 处") }
        if statsDeleted > 0 { parts.append("删除 \(statsDeleted) 段") }
        if statsFns > 0 { parts.append("提注释 \(statsFns) 条") }
        let statText = parts.isEmpty ? (replies.first ?? "已完成检查") : parts.joined(separator: "、")
        let summary = replies.first.map { "\($0)（\(statText)）" } ?? "已执行：\(statText)"

        return ChapterInstructionOutcome(resultingChapters: finalChapters, summary: summary, usage: totalUsage)
    }

    // MARK: - Helpers

    private static func formatRecentHistory(_ messages: [AIChatMessage]) -> String {
        messages.suffix(4).map { m in
            let who = m.role == .user ? "用户" : "助手"
            return "\(who)[\(m.scopeLabel)]：\(m.text.prefix(120))"
        }.joined(separator: "\n")
    }

    private static func callLLMWithRetry(
        config: GeminiAPIConfig,
        systemPrompt: String,
        userPrompt: String,
        expectJSON: Bool,
        timeoutSeconds: TimeInterval
    ) async throws -> (String, AITokenUsage) {
        let maxAttempts = 4
        for attempt in 1...maxAttempts {
            if Task.isCancelled { throw AIError.cancelled }
            do {
                return try await callLLM(
                    config: config,
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    expectJSON: expectJSON,
                    timeoutSeconds: timeoutSeconds
                )
            } catch AIError.cancelled {
                throw AIError.cancelled
            } catch {
                let isFatal: Bool = {
                    switch error {
                    case AIError.missingAPIKey, AIError.invalidURL: return true
                    case AIError.httpError(let s, _): return s == 401 || s == 402
                    default: return false
                    }
                }()
                if isFatal || attempt >= maxAttempts { throw error }
                let waitSec = min(15, attempt * 3)
                if !(await PaddleOCRService.cancellableSleep(seconds: waitSec)) { throw AIError.cancelled }
            }
        }
        throw AIError.emptyResponse
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let nl = cleaned.firstIndex(of: "\n") { cleaned = String(cleaned[cleaned.index(after: nl)...]) }
            if cleaned.hasSuffix("```") { cleaned = String(cleaned.dropLast(3)) }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let s = cleaned.firstIndex(of: "{"), let e = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[s...e])
        }
        guard let data = cleaned.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw AIError.invalidJSON(raw)
        }
        return decoded
    }

    private static func applyCustomInstructionDiff(
        originalBlocks: [ContentBlock],
        diff: BatchDiffResult,
        batchIndex: Int,
        providerShortName: String
    ) -> (blocks: [ContentBlock], footnotes: [String: String]) {
        var working = originalBlocks
        var deletedSet = Set(diff.delete.map { $0 - 1 })
        var footnotes: [String: String] = [:]

        for fix in diff.fixes {
            let idx = fix.id - 1
            let cleaned = TextFidelityEngine.cleanPaddleLaTeXFootnotes(fix.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if idx >= 0 && idx < working.count && !cleaned.isEmpty {
                working[idx].text = cleaned
                working[idx].autoTagNote = "\(providerShortName) 指令修改"
            }
        }
        for h in diff.headings {
            let idx = h.id - 1
            if idx >= 0 && idx < working.count {
                working[idx].kind = (h.level <= 2) ? .heading2 : .heading3
            }
        }
        for q in diff.quotes {
            let idx = q - 1
            if idx >= 0 && idx < working.count {
                working[idx].kind = .kaitiQuote
                working[idx].autoTagNote = "\(providerShortName) 标楷引"
            }
        }
        for l in diff.letters {
            let idx = l - 1
            if idx >= 0 && idx < working.count {
                working[idx].kind = .kaitiLetter
                working[idx].autoTagNote = "\(providerShortName) 标楷信"
            }
        }
        for c in diff.captions {
            let idx = c - 1
            if idx >= 0 && idx < working.count {
                working[idx].kind = .caption
            }
        }
        for fn in diff.footnotes {
            let m = fn.marker.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = TextFidelityEngine.cleanPaddleLaTeXFootnotes(fn.text.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !m.isEmpty && !t.isEmpty else { continue }
            let nsKey = "cmd\(batchIndex)_\(m)"
            footnotes[nsKey] = t
            if let srcID = fn.sourceBlockId { deletedSet.insert(srcID - 1) }
            if let refID = fn.refBlockId {
                let rIdx = refID - 1
                if rIdx >= 0 && rIdx < working.count {
                    let rawTok = "[[fn:\(m)]]"
                    let nsTok = "[[fn:\(nsKey)]]"
                    if working[rIdx].text.contains(rawTok) {
                        working[rIdx].text = working[rIdx].text.replacingOccurrences(of: rawTok, with: nsTok)
                    } else if !working[rIdx].text.contains(nsTok) {
                        working[rIdx].text += nsTok
                    }
                }
            }
        }
        for group in diff.merges where group.count >= 2 {
            let sorted = group.map { $0 - 1 }.filter { $0 >= 0 && $0 < working.count && !deletedSet.contains($0) }
            guard let first = sorted.first, sorted.count >= 2 else { continue }
            var combined = working[first].text
            for follow in sorted.dropFirst() {
                combined = PDFExtractionEngine.joinLineTexts(combined, working[follow].text)
                deletedSet.insert(follow)
            }
            working[first].text = combined
        }

        var result: [ContentBlock] = []
        for (idx, blk) in working.enumerated() where !deletedSet.contains(idx) {
            result.append(blk)
        }
        return (result, footnotes)
    }

    static func mapBlockKindString(_ raw: String?) -> BlockKind? {
        switch (raw ?? "").lowercased() {
        case "heading1": return .heading1
        case "heading2": return .heading2
        case "heading3": return .heading3
        case "paragraph": return .paragraph
        case "kaitiquote", "quote": return .kaitiQuote
        case "kaitiletter", "letter": return .kaitiLetter
        case "caption": return .caption
        default: return nil
        }
    }
}
