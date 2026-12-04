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

    // MARK: - 4. Targeted AI Semantic Anchor Placement (ONLY for Unanchored Footnotes — Ultra-Low Token!)

    private struct AnchorPlacementResponse: Decodable {
        struct Placement: Decodable {
            let footnoteIndex: Int
            let blockIndex: Int
            let anchorSnippet: String
        }
        let placements: [Placement]?
    }

    private static let anchorPlacementSystemPrompt = """
    你是中文学术书脚注精准定位器。OCR 漏掉了正文里极小的上标数字，请根据注释内容与正文语境，判断每条未定位脚注最应该插入在正文哪个段落的哪几个字之后。
    【输出铁律】
    - 仅输出单个合法 JSON 对象：{"placements":[{"footnoteIndex":1,"blockIndex":2,"anchorSnippet":"原文连续4至12个字"}]}
    - anchorSnippet 必须是目标段落中**逐字原样出现**的连续 4–12 个字符（通常到句末标点、引文右引号、书名号或专有名词末尾），脚注上标将被精确插在 anchorSnippet 的紧后面。
    - 如果确实无法确定某条脚注的归属，不要编造，跳过该条即可。
    """

    /// 对一章中「有注释正文但 OCR 漏掉上标锚点」的少数脚注，按页聚焦调用 AI 语义定位并精确插入到对应句尾/词尾，再从 1 重排号
    static func locateMissingAnchorsWithAI(
        in chapter: BookChapter,
        config: GeminiAPIConfig
    ) async -> (chapter: BookChapter, anchoredCount: Int, usage: AITokenUsage) {
        let initial = renumberChapter(chapter)
        guard !initial.unanchoredFootnoteIDs.isEmpty, config.hasTextKey else {
            return (initial.chapter, 0, AITokenUsage())
        }

        var working = initial.chapter
        let unanchoredSet = Set(initial.unanchoredFootnoteIDs)
        let unanchoredFns = working.footnotes.filter { unanchoredSet.contains($0.id) }
        guard !unanchoredFns.isEmpty else {
            return (working, 0, AITokenUsage())
        }

        // Group unanchored footnotes by sourcePage (or 0 if legacy nil) so we only send relevant paragraphs!
        let groupedByPage = Dictionary(grouping: unanchoredFns) { $0.sourcePage ?? 0 }
        var totalAnchored = 0
        var totalUsage = AITokenUsage()

        for page in groupedByPage.keys.sorted() {
            guard let pageFns = groupedByPage[page], !pageFns.isEmpty else { continue }

            // Collect candidate body blocks on this page (and ±1 adjacent page for cross-page stitched paragraphs)
            var candidateIndices: [Int] = []
            if page > 0 {
                candidateIndices = working.blocks.indices.filter { idx in
                    let b = working.blocks[idx]
                    guard b.kind == .paragraph || b.kind.isKaiti else { return false }
                    return abs(b.sourcePage - page) <= 1
                }
            }
            if candidateIndices.isEmpty {
                // Legacy archive without sourcePage: limit to first 24 text blocks to stay ultra-lightweight
                candidateIndices = Array(working.blocks.indices.filter {
                    working.blocks[$0].kind == .paragraph || working.blocks[$0].kind.isKaiti
                }.prefix(24))
            }
            guard !candidateIndices.isEmpty else { continue }

            let blockLines = candidateIndices.enumerated().map { (pos, realIdx) in
                "[\(pos + 1)] \(working.blocks[realIdx].text)"
            }.joined(separator: "\n")

            let fnLines = pageFns.enumerated().map { (pos, fn) in
                "(\(pos + 1)) \(fn.text)"
            }.joined(separator: "\n")

            let userPrompt = """
            以下是第 \(page > 0 ? "\(page)" : "本章") 页的正文段落（编号 [1]..[\(candidateIndices.count)]）：
            \(blockLines)

            以下是该页被 OCR 漏掉正文上标锚点的页底脚注（编号 (1)..(\(pageFns.count))）：
            \(fnLines)

            请为每条脚注找出最准确的插入段落编号 blockIndex 和紧邻插入点之前的原文片段 anchorSnippet（4–12 字），仅输出 JSON。
            """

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
                    for p in parsed.placements ?? [] {
                        let fPos = p.footnoteIndex - 1
                        let bPos = p.blockIndex - 1
                        let snippet = p.anchorSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard fPos >= 0 && fPos < pageFns.count,
                              bPos >= 0 && bPos < candidateIndices.count,
                              !snippet.isEmpty else { continue }

                        let fn = pageFns[fPos]
                        let realBlockIdx = candidateIndices[bPos]
                        let token = "[[fn:\(fn.marker)]]"

                        // Insert right after exact verbatim snippet inside the target paragraph
                        if let range = working.blocks[realBlockIdx].text.range(of: snippet) {
                            working.blocks[realBlockIdx].text.insert(contentsOf: token, at: range.upperBound)
                            totalAnchored += 1
                        }
                    }
                }
            } catch {
                // Non-fatal: keep unanchored footnote intact in chapter list
                continue
            }
        }

        let finalRenumbered = renumberChapter(working).chapter
        return (finalRenumbered, totalAnchored, totalUsage)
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
