import Foundation

/// 统一脚注精准锚定、跨页续注拼接、按章从 1 重排号与 AI 漏锚补定位引擎
enum FootnoteEngine {

    // MARK: - 1. Page-Scoped Inline Footnote Tokenization (Eliminates Per-Page ①②③ / [1][2] Collisions!)

    /// 将单页正文中的上标标记（①②③、[1]、$^{[1]}$、<sup>1</sup>、以及标点后被 OCR 压平的裸数字上标）
    /// 转换为带页码命名空间的唯一占位符 `[[fn:p{pageNum}_{marker}]]`，避免跨页重号冲突。
    static func tokenizePageInlineFootnotes(
        _ text: String,
        pageNum: Int,
        knownPageMarkers: Set<String> = []
    ) -> String {
        // Step 1: Strip PaddleOCR LaTeX superscript wrappers ($^{[1]}$, $^{\text{①}}$, $^{2}$, <sup>2</sup>) -> [[fn:N]]
        var result = PDFExtractionEngine.tokenizeInlineFootnotes(text)

        // Step 2: Safe rescue for OCR-flattened bare superscript digits immediately after Chinese punctuation
        // (e.g. "……如此。”1" or "……所载。2" or "《宋史》1"), ONLY when that exact digit exists in this page's footnotes!
        if !knownPageMarkers.isEmpty {
            let numericMarkers = knownPageMarkers.filter { Int($0) != nil && (Int($0) ?? 999) <= 30 }
            if !numericMarkers.isEmpty {
                // Match punctuation or closing book-title/quote mark followed by 1-2 digits NOT followed by another digit/year/unit
                if let rx = try? NSRegularExpression(pattern: #"([。！？；：”」』》）\)])(\d{1,2})(?![\d年月日页卷章篇节条项%％\.．\-—])"#) {
                    let matches = rx.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
                    for m in matches {
                        guard let rNum = Range(m.range(at: 2), in: result) else { continue }
                        let numStr = String(result[rNum])
                        if numericMarkers.contains(numStr) {
                            result.replaceSubrange(rNum, with: "[[fn:\(numStr)]]")
                        }
                    }
                }
            }
        }

        // Step 3: Namespace all raw [[fn:N]] tokens on this page to [[fn:p{pageNum}_N]]
        guard pageNum > 0, let rx = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else {
            return result
        }
        let matches = rx.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
        for m in matches {
            guard let rFull = Range(m.range, in: result),
                  let rKey = Range(m.range(at: 1), in: result) else { continue }
            let key = String(result[rKey]).trimmingCharacters(in: .whitespacesAndNewlines)
            // Already page-namespaced? Keep as is
            if key.hasPrefix("p") && key.contains("_") { continue }
            let normalized = PDFExtractionEngine.normalizeCircledNumber(key)
            result.replaceSubrange(rFull, with: "[[fn:p\(pageNum)_\(normalized)]]")
        }
        return result
    }

    // MARK: - 2. Cross-Page Footnote Continuation Heuristic

    /// 判断一条脚注是否像是未完结的长脚注（用于识别下一页页底无编号的跨页续注）
    static func isLikelyIncompleteFootnote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let last = trimmed.last else { return false }
        let terminalStops: Set<Character> = ["。", "！", "？", "…", ".", "!", "?", "”", "」", "』", "》", "）", ")"]
        if !terminalStops.contains(last) {
            return true
        }
        // Check unclosed quotes or parentheses
        let openParens = trimmed.filter { $0 == "（" || $0 == "(" }.count
        let closeParens = trimmed.filter { $0 == "）" || $0 == ")" }.count
        if openParens > closeParens { return true }
        let openBook = trimmed.filter { $0 == "《" }.count
        let closeBook = trimmed.filter { $0 == "》" }.count
        if openBook > closeBook { return true }
        return false
    }

    /// 跨页续注自动拼接：如果第 P 页的最后一条脚注未完结，且第 P+1 页页底第一段无新编号（非 ①/[1] 开头）且属于页底注释区，将其无缝拼接到上一条脚注
    static func stitchCrossPageFootnoteContinuation(
        previousPageFootnotes: inout [FootnoteItem],
        continuationText: String
    ) -> Bool {
        let cleaned = continuationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !previousPageFootnotes.isEmpty else { return false }
        guard PDFExtractionEngine.matchFootnoteStart(cleaned, allowBareDigit: true) == nil else { return false }
        let lastIdx = previousPageFootnotes.count - 1
        previousPageFootnotes[lastIdx].text = PDFExtractionEngine.joinLineTexts(previousPageFootnotes[lastIdx].text, cleaned)
        return true
    }

    /// 解析 PaddleOCR-VL / PP-StructureV3 `prunedResult.parsing_res_list` 中 `block_label == "footnote"`（或页底注释块）的完整文本：
    /// - 自动拆分同一块内多条换行或并排的脚注（如 `① ... ② ...`、`[1] ...\n[2] ...`、`1. ...\n2. ...`）
    /// - 自动拼接块内多行长脚注与跨页续注
    /// - 绝不静默丢弃 `footnote` 标注块
    static func parseFootnoteBlockText(
        _ rawBlockText: String,
        pageNum: Int,
        isExplicitFootnoteLabel: Bool,
        existingPageFootnotes: inout [FootnoteItem],
        previousFootnotes: inout [FootnoteItem]
    ) {
        // 1. Clean HTML tags (convert <sup>N</sup> to [N] first so markers are preserved!) & LaTeX wrappers
        var cleaned = rawBlockText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"<sup[^>]*>\s*([^<]{1,8})\s*</sup>"#, with: "[$1] ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Strip PaddleOCR LaTeX superscript wrappers around footnote numbers ($^{[1]}$, $^{\text{①}}$, $^{1}$) -> [1]
        cleaned = TextFidelityEngine.cleanPaddleLaTeXFootnotes(cleaned)
            .replacingOccurrences(of: #"\[\[fn:(\d{1,3}|[①-⑳㉑-㊿])\]\]"#, with: "[$1] ", options: .regularExpression)

        // Split inline concatenated footnotes on the same line: e.g., "……第12页。 ② 黄炽霖……" or "……第12页。 [2] 黄炽霖……"
        cleaned = cleaned
            .replacingOccurrences(of: #"(?<=[^\n])\s+(?=[①-⑳㉑-㊿]\s*\S)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[^\n])\s+(?=\[\d{1,3}\]\s*\S)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[。！？\.》”」』）\)])\s*(?=[①-⑳㉑-㊿]\s*\S)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[。！？\.》”」』）\)])\s*(?=\[\d{1,3}\]\s*\S)"#, with: "\n", options: .regularExpression)

        let rawLines = cleaned.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in rawLines {
            // Skip pure separator lines like "———" or standalone page numbers
            if line.replacingOccurrences(of: #"[\-—–_=·\s]+"#, with: "", options: .regularExpression).isEmpty {
                continue
            }
            if line.range(of: #"^[\-\—\–·•\[\(\s]*\d{1,4}[\-\—\–·•\]\)\s]*$"#, options: .regularExpression) != nil {
                continue
            }

            if let parsed = PDFExtractionEngine.matchFootnoteStart(line, allowBareDigit: true) {
                let normMarker = PDFExtractionEngine.normalizeCircledNumber(parsed.marker)
                // Avoid duplicate if already extracted from markdown.text
                let isDup = existingPageFootnotes.contains(where: {
                    $0.sourcePage == pageNum &&
                    PDFExtractionEngine.normalizeCircledNumber($0.marker) == normMarker &&
                    ($0.text == parsed.rest || $0.text.hasPrefix(String(parsed.rest.prefix(18))))
                })
                if !isDup {
                    existingPageFootnotes.append(FootnoteItem(marker: normMarker, text: parsed.rest, sourcePage: pageNum))
                }
            } else if existingPageFootnotes.isEmpty,
                      let prevLast = previousFootnotes.last,
                      prevLast.sourcePage == pageNum - 1,
                      isLikelyIncompleteFootnote(prevLast.text),
                      stitchCrossPageFootnoteContinuation(previousPageFootnotes: &previousFootnotes, continuationText: line) {
                // Stitched cross-page continuation onto previous page's last footnote
            } else if !existingPageFootnotes.isEmpty {
                // Multi-line continuation of the current page's latest footnote
                let lastIdx = existingPageFootnotes.count - 1
                if !existingPageFootnotes[lastIdx].text.contains(line) {
                    existingPageFootnotes[lastIdx].text = PDFExtractionEngine.joinLineTexts(existingPageFootnotes[lastIdx].text, line)
                }
            } else if isExplicitFootnoteLabel {
                // Explicit `footnote`-labeled block whose leading marker was dropped by OCR: NEVER lose it!
                let isDup = existingPageFootnotes.contains(where: { $0.sourcePage == pageNum && $0.text.contains(String(line.prefix(18))) })
                if !isDup {
                    let fallbackNum = "\(existingPageFootnotes.count + 1)"
                    existingPageFootnotes.append(FootnoteItem(marker: fallbackNum, text: line, sourcePage: pageNum))
                }
            }
        }
    }

    // MARK: - 3. Deterministic Per-Chapter Binding & Renumbering (1, 2, 3...)

    struct RenumberResult {
        let chapter: BookChapter
        let matchedCount: Int
        let unanchoredFootnoteIDs: [UUID]
    }

    /// 核心重排器：严格按单章阅读顺序从 1 重新编号（1, 2, 3…）
    /// - 优先按 `(sourcePage, rawMarker)` 精准一对一配对，彻底解决每页 ①②③ 撞号问题
    /// - 兼容历史旧存档（无 `sourcePage` 或纯 `[[fn:1]]`）
    /// - 绝不静默丢弃任何未找到正文锚点的脚注（保留在章末列表并返回其 ID 供 AI 补定位或校对提示）
    static func renumberChapter(_ chapter: BookChapter) -> RenumberResult {
        var blocks = chapter.blocks
        let originalFootnotes = chapter.footnotes
        var usedFnIndices = Set<Int>()
        var tokenToNewNumber: [String: String] = [:]
        var orderedFootnotes: [FootnoteItem] = []
        var nextNum = 1

        guard let rx = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else {
            return RenumberResult(chapter: chapter, matchedCount: 0, unanchoredFootnoteIDs: [])
        }

        // Helper: find best unused footnote index matching a raw token on a given block page
        func findBestFootnoteIndex(rawKey: String, blockPage: Int) -> Int? {
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)

            // Parse optional page prefix: p{page}_{marker}
            var explicitPage: Int? = nil
            var cleanMarker = trimmedKey
            if trimmedKey.hasPrefix("p"), let under = trimmedKey.firstIndex(of: "_") {
                let pStr = String(trimmedKey[trimmedKey.index(after: trimmedKey.startIndex)..<under])
                if let pInt = Int(pStr) {
                    explicitPage = pInt
                    cleanMarker = String(trimmedKey[trimmedKey.index(after: under)...])
                }
            } else {
                // Strip legacy batch/orig prefixes if any (e.g., b3_1 or orig_1)
                cleanMarker = trimmedKey.replacingOccurrences(of: #"^(?:b\d+_|c\d+_raw_|orig_)"#, with: "", options: .regularExpression)
            }
            cleanMarker = PDFExtractionEngine.normalizeCircledNumber(cleanMarker)

            let targetPage = explicitPage ?? blockPage

            // Priority 1: Exact page + exact marker
            if targetPage > 0,
               let idx = originalFootnotes.indices.first(where: {
                   !usedFnIndices.contains($0) &&
                   originalFootnotes[$0].sourcePage == targetPage &&
                   PDFExtractionEngine.normalizeCircledNumber(originalFootnotes[$0].marker) == cleanMarker
               }) {
                return idx
            }

            // Priority 2: Adjacent page (+1 or -1, for paragraphs stitched across a page break) + exact marker
            if targetPage > 0,
               let idx = originalFootnotes.indices.first(where: {
                   !usedFnIndices.contains($0) &&
                   originalFootnotes[$0].sourcePage != nil &&
                   abs((originalFootnotes[$0].sourcePage ?? -99) - targetPage) <= 1 &&
                   PDFExtractionEngine.normalizeCircledNumber(originalFootnotes[$0].marker) == cleanMarker
               }) {
                return idx
            }

            // Priority 3: Earliest unused footnote with exact marker (handles legacy archives where sourcePage == nil)
            if let idx = originalFootnotes.indices.first(where: {
                !usedFnIndices.contains($0) &&
                PDFExtractionEngine.normalizeCircledNumber(originalFootnotes[$0].marker) == cleanMarker
            }) {
                return idx
            }

            return nil
        }

        // Pass 1: Walk every block in strict reading order, bind tokens -> footnotes, and assign 1, 2, 3...
        for bIdx in blocks.indices {
            guard blocks[bIdx].kind != .image && blocks[bIdx].kind != .divider else { continue }
            let text = blocks[bIdx].text
            let matches = rx.matches(in: text, range: NSRange(text.startIndex..., in: text))
            guard !matches.isEmpty else { continue }

            let blockPage = blocks[bIdx].sourcePage
            // First resolve in forward reading order so numbering is strictly 1, 2, 3... left-to-right
            var replacements: [(range: NSRange, newToken: String)] = []
            for m in matches {
                guard let rKey = Range(m.range(at: 1), in: text) else { continue }
                let rawKey = String(text[rKey])
                let isNamespaced = (rawKey.hasPrefix("p") && rawKey.contains("_")) || (rawKey.hasPrefix("b") && rawKey.contains("_"))

                // If namespaced token was already bound earlier in this chapter (same note referenced twice), reuse its number
                if isNamespaced, let existingNum = tokenToNewNumber[rawKey] {
                    replacements.append((m.range, "[[fn:\(existingNum)]]"))
                    continue
                }

                if let matchedIdx = findBestFootnoteIndex(rawKey: rawKey, blockPage: blockPage) {
                    usedFnIndices.insert(matchedIdx)
                    let newNum = "\(nextNum)"
                    nextNum += 1
                    if isNamespaced {
                        tokenToNewNumber[rawKey] = newNum
                    }
                    var fn = originalFootnotes[matchedIdx]
                    fn.marker = newNum
                    orderedFootnotes.append(fn)
                    replacements.append((m.range, "[[fn:\(newNum)]]"))
                } else {
                    // Unmatched inline token (e.g., footnote text missing): clean any internal prefix cleanly
                    let fallback = rawKey.replacingOccurrences(of: #"^(?:p\d+_|b\d+_|c\d+_raw_|orig_)"#, with: "", options: .regularExpression)
                    replacements.append((m.range, "[[fn:\(fallback)]]"))
                }
            }

            var rewritten = text
            for item in replacements.reversed() {
                if let r = Range(item.range, in: rewritten) {
                    rewritten.replaceSubrange(r, with: item.newToken)
                }
            }
            blocks[bIdx].text = rewritten
        }

        let matchedCount = orderedFootnotes.count
        var unanchoredIDs: [UUID] = []

        // Pass 2: Preserve any unanchored footnotes at the end with sequential numbering (NEVER silently drop!)
        for idx in originalFootnotes.indices where !usedFnIndices.contains(idx) {
            var fn = originalFootnotes[idx]
            fn.marker = "\(nextNum)"
            nextNum += 1
            orderedFootnotes.append(fn)
            unanchoredIDs.append(fn.id)
        }

        var updated = chapter
        updated.blocks = blocks
        updated.footnotes = orderedFootnotes
        return RenumberResult(chapter: updated, matchedCount: matchedCount, unanchoredFootnoteIDs: unanchoredIDs)
    }

    static func renumberAllChapters(_ chapters: [BookChapter]) -> [BookChapter] {
        chapters.map { renumberChapter($0).chapter }
    }

    /// 章节拆分时，按正文引用的标记与页码将原章脚注精准分配到前半章与后半章，并各自从 1 重排号
    static func partitionAndRenumberAfterSplit(
        firstBlocks: [ContentBlock],
        secondBlocks: [ContentBlock],
        originalFootnotes: [FootnoteItem]
    ) -> (firstBlocks: [ContentBlock], firstFootnotes: [FootnoteItem], secondBlocks: [ContentBlock], secondFootnotes: [FootnoteItem]) {
        let firstTokens = Set(firstBlocks.flatMap { extractRawTokens(from: $0.text) })
        let secondTokens = Set(secondBlocks.flatMap { extractRawTokens(from: $0.text) })
        let splitStartPage = secondBlocks.map(\.sourcePage).min() ?? Int.max

        var firstFns: [FootnoteItem] = []
        var secondFns: [FootnoteItem] = []

        for fn in originalFootnotes {
            let m = PDFExtractionEngine.normalizeCircledNumber(fn.marker)
            let pKey = fn.sourcePage.map { "p\($0)_\(m)" }
            let inFirst = firstTokens.contains(m) || (pKey.map { firstTokens.contains($0) } ?? false)
            let inSecond = secondTokens.contains(m) || (pKey.map { secondTokens.contains($0) } ?? false)

            if inFirst && !inSecond {
                firstFns.append(fn)
            } else if inSecond && !inFirst {
                secondFns.append(fn)
            } else if let sp = fn.sourcePage, sp >= splitStartPage {
                secondFns.append(fn)
            } else if inFirst {
                firstFns.append(fn)
            } else {
                secondFns.append(fn)
            }
        }

        let r1 = renumberChapter(BookChapter(title: "", blocks: firstBlocks, footnotes: firstFns)).chapter
        let r2 = renumberChapter(BookChapter(title: "", blocks: secondBlocks, footnotes: secondFns)).chapter
        return (r1.blocks, r1.footnotes, r2.blocks, r2.footnotes)
    }

    /// 合并多个章节前，先给每章的 `[[fn:N]]` 与脚注加上章内临时前缀防止撞号，合并后统一从 1 重排号
    static func mergeChaptersSafely(_ chapters: [BookChapter]) -> (blocks: [ContentBlock], footnotes: [FootnoteItem]) {
        guard let first = chapters.first else { return ([], []) }
        var combinedBlocks: [ContentBlock] = []
        var combinedFootnotes: [FootnoteItem] = []

        for (cOffset, ch) in chapters.enumerated() {
            let prefix = "p\(90000 + cOffset)_"
            if cOffset > 0 {
                var h = ContentBlock(kind: .heading2, text: ch.title, sourcePage: ch.blocks.first?.sourcePage ?? 1)
                h.autoTagNote = "由合并章节转换"
                combinedBlocks.append(h)
            }
            for blk in ch.blocks {
                var copy = blk
                copy.text = addTemporaryPrefix(to: copy.text, prefix: prefix)
                combinedBlocks.append(copy)
            }
            for fn in ch.footnotes {
                var copy = fn
                copy.sourcePage = 90000 + cOffset
                combinedFootnotes.append(copy)
            }
        }

        let dummy = BookChapter(title: first.title, level: first.level, blocks: combinedBlocks, footnotes: combinedFootnotes)
        let renumbered = renumberChapter(dummy).chapter
        return (renumbered.blocks, renumbered.footnotes)
    }

    // MARK: - 3b. Complete Footnote Stripping (When User Disables "识别脚注" Toggle)

    /// 关闭「识别脚注」时，彻底清除正文中的一切脚注上标标记（[[fn:...]]、①–㊿、<sup>、[1]、LaTeX 上标），只保留纯净正文
    static func stripInlineFootnoteMarkers(from text: String) -> String {
        guard !text.isEmpty else { return text }
        var s = TextFidelityEngine.cleanPaddleLaTeXFootnotes(text)
        // 1. Remove [[fn:...]] tokens
        s = s.replacingOccurrences(of: #"\s*\[\[fn:[^\]]+\]\]"#, with: "", options: .regularExpression)
        // 2. Remove circled numbers ①..⑳, ㉑..㊿
        s = s.replacingOccurrences(of: #"[①-⑳㉑-㊿]"#, with: "", options: .regularExpression)
        // 3. Remove bracketed footnote indices [1]..[999], 〔1〕
        s = s.replacingOccurrences(of: #"(?<=[^\s])\[(\d{1,3})\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"〔\d{1,3}〕"#, with: "", options: .regularExpression)
        // 4. Remove residual <sup>...</sup> tags
        s = s.replacingOccurrences(of: #"<sup[^>]*>\s*[^<]{1,8}\s*</sup>"#, with: "", options: [.regularExpression, .caseInsensitive])
        // 5. Collapse stray double spaces left behind
        s = s.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripAllFootnotes(from blocks: [ContentBlock]) -> [ContentBlock] {
        blocks.map { blk in
            guard blk.kind != .image && blk.kind != .table && blk.kind != .divider else { return blk }
            var copy = blk
            copy.text = stripInlineFootnoteMarkers(from: blk.text)
            return copy
        }
    }

    // MARK: - 4. Ultra-Low-Token Targeted AI Semantic Anchor Placement (Local 0-Token Rescue + Compact Batched AI!)

    private struct AnchorPlacementResponse: Decodable {
        struct CompactPlacement: Decodable {
            let f: Int
            let b: Int
            let s: String
        }
        struct LegacyPlacement: Decodable {
            let footnoteIndex: Int
            let blockIndex: Int
            let anchorSnippet: String
        }
        let p: [CompactPlacement]?
        let placements: [LegacyPlacement]?
    }

    private static let anchorPlacementSystemPrompt = """
    你是学术书脚注极简定位器。输入含若干未定位脚注 F1..Fk，每条仅附同页 2–3 段候选正文 B1..Bm。
    仅输出单个紧凑 JSON：{"p":[{"f":1,"b":2,"s":"原文4至10字"}]}
    规则：s 必须是对应候选段中逐字原样出现的连续 4–10 个字符（通常到句末标点、引文引号、书名号或人名末尾），上标将插在 s 紧后面；无法确定则跳过。
    """

    /// 对一章中「有注释正文但 OCR 漏掉上标锚点」的少数脚注：
    /// 1) 先用 0 Token 本地词面/书名/引文精准匹配直接锚定
    /// 2) 仅对剩余未定位的孤儿脚注，每条仅取同页最相关的 2–3 段正文（截断至 ≤220 字），每 10 条打包一次发给 AI，省 85%+ Token！
    static func locateMissingAnchorsWithAI(
        in chapter: BookChapter,
        config: GeminiAPIConfig
    ) async -> (chapter: BookChapter, anchoredCount: Int, usage: AITokenUsage) {
        guard config.enableFootnoteExtraction else {
            return (chapter, 0, AITokenUsage())
        }
        let initial = renumberChapter(chapter)
        guard !initial.unanchoredFootnoteIDs.isEmpty else {
            return (initial.chapter, 0, AITokenUsage())
        }

        var working = initial.chapter
        let unanchoredSet = Set(initial.unanchoredFootnoteIDs)
        let unanchoredFns = working.footnotes.filter { unanchoredSet.contains($0.id) }
        guard !unanchoredFns.isEmpty else {
            return (working, 0, AITokenUsage())
        }

        var totalAnchored = 0
        var stillUnanchored: [FootnoteItem] = []

        // Step 1: Fast 0-Token Local Rescue (exact book title 《...》 / unique quoted term / unique author surname on same page)
        for fn in unanchoredFns {
            let page = fn.sourcePage ?? 0
            let candidates = selectCandidateBlocksForFootnote(fn: fn, page: page, in: working.blocks, maxCount: 3)
            if let localMatch = tryLocalZeroTokenAnchor(fn: fn, candidateIndices: candidates, blocks: working.blocks) {
                let token = "[[fn:\(fn.marker)]]"
                if let range = working.blocks[localMatch.blockIdx].text.range(of: localMatch.snippet) {
                    working.blocks[localMatch.blockIdx].text.insert(contentsOf: token, at: range.upperBound)
                    totalAnchored += 1
                    continue
                }
            }
            stillUnanchored.append(fn)
        }

        // Step 2: Batched Ultra-Compact AI Call (up to 10 orphan footnotes per single LLM request, ONLY 2-3 nearby paragraphs each!)
        var totalUsage = AITokenUsage()
        if !stillUnanchored.isEmpty && config.hasTextKey {
            let maxFnsPerCall = 10
            var offset = 0
            while offset < stillUnanchored.count {
                if Task.isCancelled { break }
                let slice = Array(stillUnanchored[offset..<min(stillUnanchored.count, offset + maxFnsPerCall)])
                offset += maxFnsPerCall

                // Collect compact candidate blocks per footnote (deduplicated across the batch)
                var uniqueBlockIndices: [Int] = []
                var blockIndexToLocalID: [Int: Int] = [:]
                var fnEntries: [(fnPos: Int, fn: FootnoteItem, candIDs: [Int])] = []

                for (pos, fn) in slice.enumerated() {
                    let page = fn.sourcePage ?? 0
                    let cands = selectCandidateBlocksForFootnote(fn: fn, page: page, in: working.blocks, maxCount: 3)
                    guard !cands.isEmpty else { continue }
                    var localIDs: [Int] = []
                    for realIdx in cands {
                        if let existing = blockIndexToLocalID[realIdx] {
                            localIDs.append(existing)
                        } else {
                            let newID = uniqueBlockIndices.count + 1
                            uniqueBlockIndices.append(realIdx)
                            blockIndexToLocalID[realIdx] = newID
                            localIDs.append(newID)
                        }
                    }
                    fnEntries.append((pos + 1, fn, localIDs))
                }
                guard !fnEntries.isEmpty && !uniqueBlockIndices.isEmpty else { continue }

                let blockLines = uniqueBlockIndices.enumerated().map { (i, realIdx) in
                    let compactText = compactParagraphForFootnoteAI(working.blocks[realIdx].text, maxChars: 220)
                    return "B\(i + 1): \(compactText)"
                }.joined(separator: "\n")

                let fnLines = fnEntries.map { entry in
                    let candList = entry.candIDs.map { "B\($0)" }.joined(separator: ",")
                    let compactFn = entry.fn.text.count > 120 ? String(entry.fn.text.prefix(120)) + "…" : entry.fn.text
                    return "F\(entry.fnPos) [候选:\(candList)]: \(compactFn)"
                }.joined(separator: "\n")

                let userPrompt = "正文候选段：\n\(blockLines)\n\n待定位脚注：\n\(fnLines)\n\n仅输出 JSON。"

                do {
                    let (rawJSON, usage) = try await GeminiAIService.callLLM(
                        config: config,
                        systemPrompt: anchorPlacementSystemPrompt,
                        userPrompt: userPrompt,
                        expectJSON: true,
                        timeoutSeconds: 90
                    )
                    totalUsage.promptTokens += usage.promptTokens
                    totalUsage.cacheHitTokens += usage.cacheHitTokens
                    totalUsage.completionTokens += usage.completionTokens

                    if let parsed = parseAnchorPlacementJSON(rawJSON) {
                        var pairs: [(fIdx: Int, bIdx: Int, snippet: String)] = []
                        if let compact = parsed.p {
                            pairs = compact.map { ($0.f, $0.b, $0.s) }
                        } else if let legacy = parsed.placements {
                            pairs = legacy.map { ($0.footnoteIndex, $0.blockIndex, $0.anchorSnippet) }
                        }

                        for item in pairs {
                            let fPos = item.fIdx - 1
                            let bPos = item.bIdx - 1
                            let snippet = item.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard fPos >= 0 && fPos < slice.count,
                                  bPos >= 0 && bPos < uniqueBlockIndices.count,
                                  !snippet.isEmpty else { continue }

                            let fn = slice[fPos]
                            let realBlockIdx = uniqueBlockIndices[bPos]
                            let token = "[[fn:\(fn.marker)]]"
                            if !working.blocks[realBlockIdx].text.contains(token),
                               let range = working.blocks[realBlockIdx].text.range(of: snippet) {
                                working.blocks[realBlockIdx].text.insert(contentsOf: token, at: range.upperBound)
                                totalAnchored += 1
                            }
                        }
                    }
                } catch {
                    continue
                }
            }
        }

        let finalRenumbered = renumberChapter(working).chapter
        return (finalRenumbered, totalAnchored, totalUsage)
    }

    /// 仅选取与该孤儿脚注同页（或无同页时取 ±1 页）且相关性最高的 2–3 段候选正文
    private static func selectCandidateBlocksForFootnote(
        fn: FootnoteItem,
        page: Int,
        in blocks: [ContentBlock],
        maxCount: Int
    ) -> [Int] {
        var pool: [Int] = []
        if page > 0 {
            pool = blocks.indices.filter { idx in
                let b = blocks[idx]
                return (b.kind == .paragraph || b.kind.isKaiti) && b.sourcePage == page
            }
            if pool.isEmpty {
                pool = blocks.indices.filter { idx in
                    let b = blocks[idx]
                    return (b.kind == .paragraph || b.kind.isKaiti) && abs(b.sourcePage - page) <= 1
                }
            }
        }
        if pool.isEmpty {
            pool = Array(blocks.indices.filter { blocks[$0].kind == .paragraph || blocks[$0].kind.isKaiti }.prefix(6))
        }
        guard pool.count > maxCount else { return pool }

        // Score by lexical cue overlap (book titles 《...》, quoted terms, 2-4 char keywords) and prefer top 2-3
        let cues = extractFootnoteKeywords(fn.text)
        let scored = pool.map { idx -> (idx: Int, score: Int) in
            let text = blocks[idx].text
            var sc = 0
            for cue in cues where text.contains(cue) {
                sc += (cue.hasPrefix("《") ? 5 : 2)
            }
            return (idx, sc)
        }
        let sorted = scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.idx < b.idx
        }
        return sorted.prefix(maxCount).map(\.idx).sorted()
    }

    private static func extractFootnoteKeywords(_ fnText: String) -> [String] {
        var cues: [String] = []
        // Extract 《book titles》 and “quoted phrases”
        for pat in [#"《([^》]{2,18})》"#, #"“([^”]{2,18})”"#, #"「([^」]{2,18})」"#] {
            if let rx = try? NSRegularExpression(pattern: pat) {
                for m in rx.matches(in: fnText, range: NSRange(fnText.startIndex..., in: fnText)) {
                    if let rFull = Range(m.range, in: fnText) { cues.append(String(fnText[rFull])) }
                    if let rInner = Range(m.range(at: 1), in: fnText) { cues.append(String(fnText[rInner])) }
                }
            }
        }
        // Extract capitalized English words (>= 4 chars, e.g., author surnames)
        if let rx = try? NSRegularExpression(pattern: #"\b[A-Z][a-z]{3,16}\b"#) {
            for m in rx.matches(in: fnText, range: NSRange(fnText.startIndex..., in: fnText)).prefix(6) {
                if let r = Range(m.range, in: fnText) { cues.append(String(fnText[r])) }
            }
        }
        return cues
    }

    /// 0-Token 本地精准锚定：若脚注中的《书名》或引号词在同页候选段中仅唯一出现一次，直接锚定到其末尾
    private static func tryLocalZeroTokenAnchor(
        fn: FootnoteItem,
        candidateIndices: [Int],
        blocks: [ContentBlock]
    ) -> (blockIdx: Int, snippet: String)? {
        let cues = extractFootnoteKeywords(fn.text).filter { $0.hasPrefix("《") || $0.hasPrefix("“") || $0.hasPrefix("「") }
        for cue in cues {
            let matchingBlocks = candidateIndices.filter { blocks[$0].text.contains(cue) }
            if matchingBlocks.count == 1 {
                return (matchingBlocks[0], cue)
            }
        }
        return nil
    }

    private static func compactParagraphForFootnoteAI(_ text: String, maxChars: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxChars else { return trimmed }
        let headLen = Int(Double(maxChars) * 0.58)
        let tailLen = maxChars - headLen - 1
        return String(trimmed.prefix(headLen)) + "…" + String(trimmed.suffix(max(20, tailLen)))
    }

    /// 找出本章目前尚未在正文中找到锚点的脚注 ID 集合（用于 UI 高亮与统计）
    static func unanchoredFootnoteIDs(in chapter: BookChapter) -> Set<UUID> {
        let usedTokens = Set(chapter.blocks.flatMap { extractRawTokens(from: $0.text) })
        var missing = Set<UUID>()
        for fn in chapter.footnotes {
            let m = PDFExtractionEngine.normalizeCircledNumber(fn.marker)
            let pKey = fn.sourcePage.map { "p\($0)_\(m)" }
            let matched = usedTokens.contains(fn.marker) || usedTokens.contains(m) || (pKey.map { usedTokens.contains($0) } ?? false)
            if !matched {
                missing.insert(fn.id)
            }
        }
        return missing
    }

    // MARK: - Private Helpers

    static func extractRawTokens(from text: String) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else { return [] }
        return rx.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            Range(m.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func addTemporaryPrefix(to text: String, prefix: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else { return text }
        let matches = rx.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        var out = text
        for m in matches {
            guard let rFull = Range(m.range, in: out),
                  let rKey = Range(m.range(at: 1), in: out) else { continue }
            let raw = String(out[rKey])
            let clean = raw.replacingOccurrences(of: #"^(?:p\d+_|b\d+_|c\d+_raw_|orig_)"#, with: "", options: .regularExpression)
            out.replaceSubrange(rFull, with: "[[fn:\(prefix)\(clean)]]")
        }
        return out
    }

    private static func parseAnchorPlacementJSON(_ raw: String) -> AnchorPlacementResponse? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let nl = cleaned.firstIndex(of: "\n") { cleaned = String(cleaned[cleaned.index(after: nl)...]) }
            if cleaned.hasSuffix("```") { cleaned = String(cleaned.dropLast(3)) }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AnchorPlacementResponse.self, from: data)
    }
}
