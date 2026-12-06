import Foundation
import CryptoKit

/// 文本保真护栏、跨块去重校验、确定性本地 OCR 清洗、跨页断句缝合、中文学术高频 OCR 规则层与版式门控引擎
enum TextFidelityEngine {

    // MARK: - 0. Stable SHA-256 Digest & Idempotent Deterministic OCR Pre-Cleaner

    static func sha256Short(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 100% 确定性且幂等的本地 OCR 文本清洗（调用两次结果字节级一致）：
    /// - 清理 PaddleOCR LaTeX 脚注外壳
    /// - 合并英文行末连字符断词 (exam- + ple -> example)
    /// - 空白规范化（制表符/全角空格/连续空格 -> 单空格，去除汉字间多余空格）
    /// - 标点规范化（中文全角标点去周边多余空格，汉字间半角逗号/冒号/问号/叹号转全角）
    /// - 常见 OCR 上下文混淆固定映射（年份 l/I/O -> 1/0 + 学术高频错字词表）
    static func deterministicCleanOCRText(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var s = cleanPaddleLaTeXFootnotes(raw)

        // 1. Line-end English hyphenation merge
        s = s.replacingOccurrences(of: #"([A-Za-z]{2,})\-\s*[\r\n]+\s*([a-z]{2,})"#, with: "$1$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([A-Za-z]{2,})\-\s+([a-z]{2,})"#, with: "$1$2", options: .regularExpression)

        // 2. Whitespace normalization (tabs, full-width spaces, NBSP -> single ASCII space)
        s = s.replacingOccurrences(of: "\u{3000}", with: " ")
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        s = s.replacingOccurrences(of: "\t", with: " ")
        s = s.replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)

        // Remove stray spaces between CJK characters (idempotent, run twice for overlapping pairs like "中 国 史")
        for _ in 0..<2 {
            s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}]) ([\u{4E00}-\u{9FFF}])"#, with: "$1$2", options: .regularExpression)
        }
        // Remove stray spaces adjacent to Chinese full-width punctuation
        s = s.replacingOccurrences(of: #"\s+([，。！？；：、）》」』”])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([（《「『“])\s+"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([，。！？；：、])\s+([\u{4E00}-\u{9FFF}])"#, with: "$1$2", options: .regularExpression)

        // 3. Deterministic punctuation normalization between CJK characters
        s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}]),([\u{4E00}-\u{9FFF}])"#, with: "$1，$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}]);([\u{4E00}-\u{9FFF}])"#, with: "$1；$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}])\?"#, with: "$1？", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}])!"#, with: "$1！", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([\u{4E00}-\u{9FFF}]):([\u{4E00}-\u{9FFF}“「『])"#, with: "$1：$2", options: .regularExpression)

        // 4. Context-safe OCR digit/letter confusion (e.g. "l949年" -> "1949年", "19O5年" -> "1905年")
        s = s.replacingOccurrences(of: #"(?<![A-Za-z])[lI](\d{3}年)"#, with: "1$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\d{2})O(\d年)"#, with: "$10$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\d{3})O(年)"#, with: "$10$2", options: .regularExpression)

        // 5. High-frequency Chinese academic OCR confusion rules
        let (ruleFixed, _, _) = applyAcademicOCRRules(s, isHeading: false)
        return ruleFixed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 基于位置与跨页重复频率的确定性页眉/页脚/独立页码移除（不依赖 LLM）
    static func removeRepeatingPageHeadersFooters(_ blocks: [ContentBlock]) -> (blocks: [ContentBlock], removedCount: Int) {
        guard blocks.count >= 6 else { return (blocks, 0) }

        var pagesByNum: [Int: [Int]] = [:]
        for (i, blk) in blocks.enumerated() where blk.kind != .image && blk.kind != .table && blk.kind != .divider {
            pagesByNum[blk.sourcePage, default: []].append(i)
        }

        var edgeFreq: [String: Set<Int>] = [:]
        for (page, idxs) in pagesByNum {
            // Inspect top-2 and bottom-2 blocks on each page (catches alternating headers + page-number + galley proof slugs)
            var edgeIndices: [Int] = []
            if let f = idxs.first { edgeIndices.append(f) }
            if idxs.count >= 2 { edgeIndices.append(idxs[1]) }
            if let l = idxs.last, !edgeIndices.contains(l) { edgeIndices.append(l) }
            if idxs.count >= 2 {
                let secondLast = idxs[idxs.count - 2]
                if !edgeIndices.contains(secondLast) { edgeIndices.append(secondLast) }
            }
            for edgeIdx in edgeIndices {
                let norm = normalizeHeaderCandidate(blocks[edgeIdx].text)
                if !norm.isEmpty && norm.count <= 48 {
                    edgeFreq[norm, default: []].insert(page)
                }
            }
        }
        // Threshold >= 2 catches alternating odd/even English running headers (e.g. "PROMISE ME, AMERICA" / "JOE BIDEN")
        let repeatingHeaders = Set(edgeFreq.filter { $0.value.count >= 2 && $0.key.count <= 42 }.keys)

        var kept: [ContentBlock] = []
        var removed = 0
        for (i, blk) in blocks.enumerated() {
            if blk.kind == .image || blk.kind == .table || blk.kind == .divider {
                kept.append(blk)
                continue
            }
            let trimmed = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if ClutterCleaner.isGalleyProofSlug(trimmed) || ClutterCleaner.isAncientCenterFoldNoise(trimmed) {
                removed += 1
                continue
            }
            let pageIdxs = pagesByNum[blk.sourcePage] ?? []
            let isEdge = (pageIdxs.first == i)
                || (pageIdxs.last == i)
                || (pageIdxs.count >= 2 && pageIdxs[1] == i)
                || (pageIdxs.count >= 2 && pageIdxs[pageIdxs.count - 2] == i)
            if isEdge {
                let norm = normalizeHeaderCandidate(trimmed)
                if (repeatingHeaders.contains(norm) && !PDFExtractionEngine.matchesLevel1Heading(trimmed))
                    || isStandalonePageNumberLine(trimmed) {
                    removed += 1
                    continue
                }
            }
            kept.append(blk)
        }
        return (kept, removed)
    }

    private static func normalizeHeaderCandidate(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed
            .replacingOccurrences(of: #"^[\d·•\-—\s]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\d·•\-—\s]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func isStandalonePageNumberLine(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && t.count <= 16 else { return false }
        return t.range(of: #"^(?:[-—·•\s]*\d{1,4}[-—·•\s]*|[-—·•\s]*[ivxlcdmIVXLCDM]{1,6}[-—·•\s]*|第\s*\d{1,4}\s*页|[Pp]\.?\s*\d{1,4})$"#, options: .regularExpression) != nil
    }

    // MARK: - 0b. Deterministic Idempotent Cross-Page & Mid-Sentence Paragraph Stitcher

    /// 自动缝合跨页或句中错断的段落（含跨页插图隔断、未闭合引号、英文连字符断词），幂等且零丢字。
    static func stitchBrokenParagraphs(_ blocks: [ContentBlock]) -> (blocks: [ContentBlock], mergedCount: Int) {
        guard blocks.count >= 2 else { return (blocks, 0) }

        var result: [ContentBlock] = []
        var mergedCount = 0
        var i = 0

        while i < blocks.count {
            let current = blocks[i]
            guard current.kind == .paragraph else {
                result.append(current)
                i += 1
                continue
            }

            if let prevParaIdx = findMergeablePreviousParagraphIndex(in: result),
               shouldStitchParagraphs(prev: result[prevParaIdx], next: current) {
                let joined = joinBrokenParagraphTexts(result[prevParaIdx].text, current.text)
                result[prevParaIdx].text = joined
                mergedCount += 1
                i += 1
                continue
            }

            result.append(current)
            i += 1
        }

        return (result, mergedCount)
    }

    private static func findMergeablePreviousParagraphIndex(in list: [ContentBlock]) -> Int? {
        guard !list.isEmpty else { return nil }
        var idx = list.count - 1
        var skippedFloats = 0
        while idx >= 0 {
            let kind = list[idx].kind
            if kind == .paragraph {
                return idx
            }
            if (kind == .image || kind == .caption) && skippedFloats < 2 {
                skippedFloats += 1
                idx -= 1
                continue
            }
            return nil
        }
        return nil
    }

    static func shouldStitchParagraphs(prev: ContentBlock, next: ContentBlock) -> Bool {
        guard prev.kind == .paragraph && next.kind == .paragraph else { return false }
        let a = prev.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty && !b.isEmpty else { return false }

        if looksLikeNewStructuralStart(b) { return false }
        if a.count <= 24 && !a.contains("，") && !a.contains(",") && !a.contains("、") && !hasUnclosedQuote(a) {
            return false
        }

        if hasUnclosedQuote(a) { return true }

        if a.hasSuffix("-"), let firstB = b.first, firstB.isASCII && firstB.isLowercase {
            return true
        }

        let aCore = a.replacingOccurrences(of: #"(?:\s*\[\[fn:[^\]]+\]\])+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastChar = aCore.last else { return false }

        let strongEndings: Set<Character> = ["。", "！", "？", "…", "!", "?"]
        if strongEndings.contains(lastChar) { return false }

        let closingQuotes: Set<Character> = ["”", "’", "」", "』", "）", ")", "】", "》"]
        if closingQuotes.contains(lastChar) {
            let beforeClose = aCore.dropLast().last
            if let bc = beforeClose, strongEndings.contains(bc) || bc == "." || bc == "：" || bc == ":" {
                return false
            }
            if let bc = beforeClose, !strongEndings.contains(bc) && aCore.count >= 25 {
                return true
            }
            return false
        }

        if lastChar == "." || lastChar == "：" || lastChar == ":" {
            return false
        }

        return true
    }

    private static func hasUnclosedQuote(_ text: String) -> Bool {
        let pairs: [(Character, Character)] = [("“", "”"), ("「", "」"), ("『", "』")]
        for (openCh, closeCh) in pairs {
            var depth = 0
            for ch in text {
                if ch == openCh { depth += 1 }
                else if ch == closeCh { depth = max(0, depth - 1) }
            }
            if depth > 0 { return true }
        }
        return false
    }

    private static func looksLikeNewStructuralStart(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if PDFExtractionEngine.matchFootnoteStart(t) != nil { return true }
        if PDFExtractionEngine.looksLikeLetter(t) { return true }
        if PDFExtractionEngine.matchesLevel1Heading(t) { return true }
        let patterns = [
            #"^第[一二三四五六七八九十百千万\d]+[卷编部章节讲回篇]"#,
            #"^[一二三四五六七八九十]{1,3}、"#,
            #"^[（\(][一二三四五六七八九十\d]{1,3}[）\)]"#,
            #"^\d{1,2}[\.、\s]"#,
            #"^(?:序言|前言|引言|导论|绪论|结语|后记|附录|参考文献|目\s*录|按：|附：|注：)"#,
            #"^(?:Chapter|Section|Part|Book)\s+(?:\d+|[IVXLCDM]+|One|Two|Three|Four|Five|Six|Seven|Eight|Nine|Ten|Eleven|Twelve|Thirteen|Fourteen|Fifteen|Sixteen|Seventeen|Eighteen|Nineteen|Twenty)\b"#
        ]
        for pat in patterns {
            if t.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - 0c. English Book Normalizer (Multi-Line Chapter Merge, Drop-Cap Stitch, TOC Dot-Leader Filter)

    /// 针对英文扫描版/原版图书的确定性本地预处理：
    /// 1) 过滤印刷版目录页的点线条目（如 `ONE: History Comes Knocking . . . 1`）与 `.indd` 印样信息，防止误拆章
    /// 2) 合并多行英文大章标题（如 `CHAPTER ONE` + `HISTORY COMES` + `KNOCKING` -> `CHAPTER ONE: HISTORY COMES KNOCKING`）
    /// 3) 自动缝合英文首字下沉（Drop-Cap，如 `J` + `ANUARY 6, 2021...` -> `JANUARY 6, 2021...`）
    /// 4) 自动标记独立的英文前后辅文标题（`PREFACE` / `PROLOGUE` / `EPILOGUE` / `ACKNOWLEDGMENTS` / `NOTES` 等）为 `heading1`
    static func normalizeEnglishBookBlocks(_ blocks: [ContentBlock]) -> (blocks: [ContentBlock], normalizedCount: Int) {
        guard !blocks.isEmpty else { return (blocks, 0) }
        var out: [ContentBlock] = []
        var changes = 0
        var i = 0

        while i < blocks.count {
            var cur = blocks[i]
            if cur.kind == .image || cur.kind == .table || cur.kind == .divider {
                out.append(cur)
                i += 1
                continue
            }

            let trimmed = cur.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Strip galley proof slugs & printed TOC dot-leader lines
            if ClutterCleaner.isGalleyProofSlug(trimmed) || ClutterCleaner.isPrintedTOCDotLeader(trimmed) {
                changes += 1
                i += 1
                continue
            }

            // 2. Stitch standalone drop-cap letter (e.g. "J" + "ANUARY 6, 2021, WAS SHAPING UP...") on same page
            if trimmed.count == 1,
               let firstCh = trimmed.first,
               firstCh.isASCII && firstCh.isUppercase,
               i + 1 < blocks.count,
               blocks[i + 1].sourcePage == cur.sourcePage,
               blocks[i + 1].kind == .paragraph {
                let nextTrim = blocks[i + 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if nextTrim.count >= 8, let nextFirst = nextTrim.first, nextFirst.isASCII && nextFirst.isLetter {
                    var merged = blocks[i + 1]
                    merged.text = trimmed + nextTrim
                    out.append(merged)
                    changes += 1
                    i += 2
                    continue
                }
            }

            // 3. Multi-line English chapter opener merger:
            //    e.g. "CHAPTER ONE" followed on the SAME page by 1-2 short ALL-CAPS / Title-Case subtitle lines ("HISTORY COMES" + "KNOCKING")
            if isBareEnglishChapterHeader(trimmed) {
                var titleParts: [String] = []
                var j = i + 1
                while j < blocks.count && titleParts.count < 3 {
                    let cand = blocks[j]
                    guard cand.sourcePage == cur.sourcePage,
                          cand.kind != .image && cand.kind != .table && cand.kind != .divider else { break }
                    let ct = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isEnglishChapterSubtitleContinuation(ct) {
                        titleParts.append(ct)
                        j += 1
                    } else {
                        break
                    }
                }
                cur.kind = .heading1
                if !titleParts.isEmpty {
                    let subtitle = titleParts.joined(separator: " ")
                    cur.text = "\(trimmed): \(subtitle)"
                    changes += 1
                } else {
                    cur.text = trimmed
                }
                out.append(cur)
                i = j
                continue
            }

            // 4. Promote standalone English front/back matter headings (PREFACE, EPILOGUE, ACKNOWLEDGMENTS, NOTES, etc.)
            if cur.kind == .paragraph && trimmed.count <= 64 && PDFExtractionEngine.matchesLevel1Heading(trimmed) {
                // If followed by a short subtitle line on the same page (e.g. EPILOGUE + THE POWER OF OUR EXAMPLE), merge it!
                var j = i + 1
                var subParts: [String] = []
                if isStandaloneEnglishMatterKeyword(trimmed) {
                    while j < blocks.count && subParts.count < 2 {
                        let cand = blocks[j]
                        guard cand.sourcePage == cur.sourcePage,
                              cand.kind != .image && cand.kind != .table && cand.kind != .divider else { break }
                        let ct = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if isEnglishChapterSubtitleContinuation(ct) {
                            subParts.append(ct)
                            j += 1
                        } else {
                            break
                        }
                    }
                }
                cur.kind = .heading1
                if !subParts.isEmpty {
                    cur.text = "\(trimmed): \(subParts.joined(separator: " "))"
                }
                out.append(cur)
                changes += 1
                i = j
                continue
            }

            out.append(cur)
            i += 1
        }

        return (out, changes)
    }

    private static func isBareEnglishChapterHeader(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 5 && t.count <= 36 else { return false }
        let pattern = #"^(?:CHAPTER|PART|BOOK)\s+(?:\d{1,3}|[IVXLCDM]{1,7}|ONE|TWO|THREE|FOUR|FIVE|SIX|SEVEN|EIGHT|NINE|TEN|ELEVEN|TWELVE|THIRTEEN|FOURTEEN|FIFTEEN|SIXTEEN|SEVENTEEN|EIGHTEEN|NINETEEN|TWENTY(?:[\s\-]+(?:ONE|TWO|THREE|FOUR|FIVE|SIX|SEVEN|EIGHT|NINE))?|THIRTY(?:[\s\-]+(?:ONE|TWO|THREE|FOUR|FIVE|SIX|SEVEN|EIGHT|NINE))?|FORTY(?:[\s\-]+(?:ONE|TWO|THREE|FOUR|FIVE|SIX|SEVEN|EIGHT|NINE))?|FIFTY)[\.:]?$"#
        return t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isStandaloneEnglishMatterKeyword(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(?:PREFACE|PROLOGUE|INTRODUCTION|EPILOGUE|AFTERWORD|CONCLUSION|ACKNOWLEDGMENTS|ACKNOWLEDGEMENTS|NOTES|ENDNOTES|APPENDIX|BIBLIOGRAPHY|IMAGE\s+CREDITS|INDEX)$"#
        return t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isEnglishChapterSubtitleContinuation(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 && t.count <= 48 else { return false }
        if ClutterCleaner.isGalleyProofSlug(t) || ClutterCleaner.isPrintedTOCDotLeader(t) { return false }
        if t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!") { return false }
        // Reject drop-cap single letter or full body sentence
        if t.count == 1 { return false }
        let words = t.split(whereSeparator: { $0.isWhitespace })
        if words.count > 7 { return false }
        // Accept ALL-CAPS subtitle lines (e.g. "HISTORY COMES", "KNOCKING", "RAIL FORCE ONE")
        let letters = t.filter { $0.isASCII && $0.isLetter }
        guard !letters.isEmpty else { return false }
        let upperCount = letters.filter { $0.isUppercase }.count
        if Double(upperCount) / Double(letters.count) >= 0.80 {
            return true
        }
        // Or short Title Case subtitle without terminal punctuation
        let capitalizedWords = words.filter { $0.first?.isUppercase == true }.count
        return words.count <= 5 && Double(capitalizedWords) / Double(max(1, words.count)) >= 0.6
    }

    static func joinBrokenParagraphTexts(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        if left.hasSuffix("-"), let firstR = right.first, firstR.isASCII && firstR.isLowercase {
            return String(left.dropLast()) + right
        }
        return PDFExtractionEngine.joinLineTexts(left, right)
    }

    // MARK: - 1. Overlap Deduplication (18–350 chars sliding window) & Heading Reduplication Guard

    static func cleanHeading(_ raw: String) -> (cleaned: String, wasFixed: Bool) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var fixed = false

        // Normalize middle dot variants in headings (。 / ・ / • -> ·) and strip trailing 。
        if s.hasSuffix("。") && s.count < 50 {
            s = String(s.dropLast())
            fixed = true
        }
        let replacedDots = s
            .replacingOccurrences(of: "・", with: "·")
            .replacingOccurrences(of: "•", with: "·")
            .replacingOccurrences(of: "。", with: "·")
        if replacedDots != s {
            s = replacedDots
            fixed = true
        }

        // Trailing reduplication detection (e.g. "帝国复兴与历史出口出口" -> "帝国复兴与历史出口")
        let chars = Array(s)
        let maxTail = min(14, chars.count / 2)
        if maxTail >= 2 {
            for len in stride(from: maxTail, through: 2, by: -1) {
                let tail1 = chars[(chars.count - len)..<chars.count]
                let tail2 = chars[(chars.count - 2 * len)..<(chars.count - len)]
                if tail1.elementsEqual(tail2) {
                    s = String(chars[0..<(chars.count - len)])
                    fixed = true
                    break
                }
            }
        }
        return (s, fixed)
    }

    static func deduplicateAdjacentBlocks(
        _ blocks: [ContentBlock],
        chapterID: UUID?,
        chapterTitle: String
    ) -> (blocks: [ContentBlock], issues: [QualityIssue]) {
        var result: [ContentBlock] = []
        var issues: [QualityIssue] = []

        for var current in blocks {
            guard current.kind != .image && current.kind != .table && current.kind != .divider else {
                result.append(current)
                continue
            }

            let curTrim = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !curTrim.isEmpty else { continue }

            // Check against the last surviving text block
            if let prevIdx = result.lastIndex(where: { $0.kind != .image && $0.kind != .table && $0.kind != .divider }) {
                let prevText = result[prevIdx].text

                // Case A: Exact or near-exact duplicate paragraph (ghost repeat)
                let normPrev = normalizeForFuzzyMatch(prevText)
                let normCur = normalizeForFuzzyMatch(curTrim)
                if normCur.count >= 18 && (normPrev == normCur || normPrev.hasSuffix(normCur)) {
                    issues.append(QualityIssue(
                        category: .deduped,
                        chapterID: chapterID,
                        blockID: result[prevIdx].id,
                        chapterTitle: chapterTitle,
                        page: current.sourcePage,
                        summary: "已自动移除跨块重复段落（\(curTrim.count) 字）",
                        detail: String(curTrim.prefix(80))
                    ))
                    continue
                }

                // Case B: Sliding window suffix-prefix overlap (18..350 chars)
                if let trimLen = findOverlapPrefixLength(prev: prevText, next: curTrim, minWindow: 18, maxWindow: 350) {
                    let dropIdx = curTrim.index(curTrim.startIndex, offsetBy: trimLen)
                    let remainder = String(curTrim[dropIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    issues.append(QualityIssue(
                        category: .deduped,
                        chapterID: chapterID,
                        blockID: current.id,
                        chapterTitle: chapterTitle,
                        page: current.sourcePage,
                        summary: "已裁除跨块重叠内容（\(trimLen) 字）",
                        detail: String(curTrim.prefix(min(trimLen, 80)))
                    ))
                    if remainder.isEmpty {
                        continue
                    }
                    current.text = remainder
                }
            }

            result.append(current)
        }

        return (result, issues)
    }

    /// Finds the length of `next`'s prefix that overlaps with `prev`'s suffix (exact or punctuation-fuzzy, 18–350 chars)
    static func findOverlapPrefixLength(prev: String, next: String, minWindow: Int = 18, maxWindow: Int = 350) -> Int? {
        let prevChars = Array(prev)
        let nextChars = Array(next)
        let upper = min(maxWindow, prevChars.count, nextChars.count)
        guard upper >= minWindow else { return nil }

        // 1. Exact suffix-prefix match (longest first)
        for len in stride(from: upper, through: minWindow, by: -1) {
            let pSlice = prevChars[(prevChars.count - len)..<prevChars.count]
            let nSlice = nextChars[0..<len]
            if pSlice.elementsEqual(nSlice) {
                return len
            }
        }

        // 2. Normalized (punctuation/space-insensitive) suffix-prefix match
        let (normPrev, _) = normalizeWithMapping(prev)
        let (normNext, nextMap) = normalizeWithMapping(next)
        let normUpper = min(maxWindow, normPrev.count, normNext.count)
        guard normUpper >= minWindow else { return nil }

        for len in stride(from: normUpper, through: minWindow, by: -1) {
            let pSlice = normPrev[(normPrev.count - len)..<normPrev.count]
            let nSlice = normNext[0..<len]
            if pSlice.elementsEqual(nSlice) {
                // Map normalized index back to original character offset in `next`
                let origEndOffset = nextMap[len - 1] + 1
                return min(origEndOffset, nextChars.count)
            }
        }
        return nil
    }

    private static func normalizeForFuzzyMatch(_ text: String) -> String {
        let stripSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        return String(text.unicodeScalars.filter { !stripSet.contains($0) })
    }

    private static func normalizeWithMapping(_ text: String) -> ([Character], [Int]) {
        let stripSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        var chars: [Character] = []
        var origIndices: [Int] = []
        for (idx, ch) in text.enumerated() {
            let allStripped = ch.unicodeScalars.allSatisfy { stripSet.contains($0) }
            if !allStripped {
                chars.append(ch)
                origIndices.append(idx)
            }
        }
        return (chars, origIndices)
    }

    // MARK: - 2. Zero-Rewrite Fidelity Guardrail (Length Ratio >5% Drop & "的/地/得/了/着" Particle Guard)

    struct FidelityCheckResult {
        let accepted: Bool
        let reason: String?
    }

    static func validateTextFix(original: String, proposed: String) -> FidelityCheckResult {
        let origClean = stripFnTokensAndSpaces(original)
        let propClean = stripFnTokensAndSpaces(proposed)

        guard !propClean.isEmpty else {
            return FidelityCheckResult(accepted: false, reason: "AI 输出为空，已保留原文")
        }

        // Rule A: Length shrinkage check (> 5% drop on blocks >= 20 chars)
        if origClean.count >= 20 {
            let ratio = Double(propClean.count) / Double(origClean.count)
            if ratio < 0.95 {
                let dropPct = Int(((1.0 - ratio) * 100.0).rounded())
                return FidelityCheckResult(
                    accepted: false,
                    reason: "字数异常缩减 \(dropPct)%（原 \(origClean.count) 字 → 新 \(propClean.count) 字），疑似压缩/截断，已保留原文"
                )
            }
        }

        // Rule B: "的" frequency drop guard (catches systematic LLM deletion of "的")
        let origDe = countChar("的", in: origClean)
        let propDe = countChar("的", in: propClean)
        let deDrop = origDe - propDe
        if deDrop >= 2 || (origDe >= 1 && deDrop >= 1 && Double(propDe) / Double(origDe) < 0.6) {
            return FidelityCheckResult(
                accepted: false,
                reason: "检测到「的」字异常减少（原 \(origDe) 个 → 新 \(propDe) 个），疑似改写，已保留原文"
            )
        }

        // Rule C: General Chinese grammatical particle guard ("的/地/得/了/着")
        let particles: [Character] = ["的", "地", "得", "了", "着"]
        let origParticles = particles.reduce(0) { $0 + countChar($1, in: origClean) }
        let propParticles = particles.reduce(0) { $0 + countChar($1, in: propClean) }
        if origParticles - propParticles >= 3 {
            return FidelityCheckResult(
                accepted: false,
                reason: "虚词（的/地/得/了/着）减少 \(origParticles - propParticles) 个，疑似改写句式，已保留原文"
            )
        }

        return FidelityCheckResult(accepted: true, reason: nil)
    }

    private static func stripFnTokensAndSpaces(_ text: String) -> String {
        let noFn = text.replacingOccurrences(of: #"\[\[fn:[^\]]+\]\]"#, with: "", options: .regularExpression)
        return String(noFn.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    }

    private static func countChar(_ target: Character, in text: String) -> Int {
        var n = 0
        for ch in text where ch == target { n += 1 }
        return n
    }

    // MARK: - 4. Chinese Academic High-Frequency OCR Rule Layer

    private static let academicOCRRules: [(wrong: String, right: String)] = [
        // 土 -> 士 (Songti scan classic confusion)
        ("土族", "士族"), ("土人", "士人"), ("土大夫", "士大夫"), ("土林", "士林"),
        ("土庶", "士庶"), ("门阀土", "门阀士"), ("寒土", "寒士"), ("隐土", "隐士"),
        ("进土", "进士"), ("博土", "博士"), ("名土", "名士"), ("高土", "高士"),
        ("文土", "文士"), ("儒土", "儒士"), ("策土", "策士"), ("游土", "游士"),
        ("义土", "义士"), ("居土", "居士"), ("道土", "道士"), ("术土", "术士"),
        // 人 -> 入
        ("进人", "进入"), ("人仕", "入仕"), ("投人", "投入"), ("融人", "融入"),
        ("纳人", "纳入"), ("深人", "深入"), ("步人", "步入"), ("卷人", "卷入"),
        ("介人", "介入"), ("落人", "落入"), ("陷人", "陷入"), ("列人", "列入"),
        ("归人", "归入"), ("转人", "转入"), ("传人", "传入"), ("输人", "输入"),
        ("注人", "注入"), ("侵人", "侵入"), ("闯人", "闯入"), ("迁人", "迁入"),
        // 史 -> 吏
        ("上计史", "上计吏"), ("文法史", "文法吏"), ("刀笔史", "刀笔吏"),
        ("循史", "循吏"), ("酷史", "酷吏"), ("良史", "良吏"), ("贪史", "贪吏"),
        ("官史", "官吏"), ("胥史", "胥吏"), ("佐史", "佐吏")
    ]

    static func applyAcademicOCRRules(_ text: String, isHeading: Bool) -> (text: String, hitCount: Int, samples: [String]) {
        var result = text
        var hits = 0
        var samples: [String] = []

        for rule in academicOCRRules {
            if result.contains(rule.wrong) {
                let count = result.components(separatedBy: rule.wrong).count - 1
                result = result.replacingOccurrences(of: rule.wrong, with: rule.right)
                hits += count
                if samples.count < 4 {
                    samples.append("\(rule.wrong)→\(rule.right)")
                }
            }
        }

        if isHeading {
            let (cleaned, wasFixed) = cleanHeading(result)
            if wasFixed {
                result = cleaned
                hits += 1
                if samples.count < 4 { samples.append("标题标点/叠词规范") }
            }
        }
        return (result, hits, samples)
    }

    // MARK: - 4b. Section Numbering Continuity Audit

    static func auditNumberingContinuity(chapters: [BookChapter]) -> [QualityIssue] {
        var issues: [QualityIssue] = []
        let cnMap: [String: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
            "十一": 11, "十二": 12, "十三": 13, "十四": 14, "十五": 15
        ]

        for ch in chapters {
            var levelOneNums: [(num: Int, blockID: UUID, page: Int, title: String)] = []
            var parenNums: [(num: Int, blockID: UUID, page: Int, title: String)] = []

            for blk in ch.blocks where blk.kind == .heading2 || blk.kind == .heading3 || blk.text.count < 45 {
                let t = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let m = matchFirstGroup(pattern: #"^([一二三四五六七八九十]{1,2})、"#, in: t),
                   let val = cnMap[m] {
                    levelOneNums.append((val, blk.id, blk.sourcePage, t))
                } else if let m = matchFirstGroup(pattern: #"^[（\(]([一二三四五六七八九十]{1,2})[）\)]"#, in: t),
                          let val = cnMap[m] {
                    parenNums.append((val, blk.id, blk.sourcePage, t))
                }
            }

            checkSequence(levelOneNums, label: "「一、二、三」小节号", chapter: ch, into: &issues)
            checkSequence(parenNums, label: "「（一）（二）」序号", chapter: ch, into: &issues)
        }
        return issues
    }

    private static func checkSequence(
        _ items: [(num: Int, blockID: UUID, page: Int, title: String)],
        label: String,
        chapter: BookChapter,
        into issues: inout [QualityIssue]
    ) {
        guard items.count >= 2 else { return }
        if items[0].num > 1 {
            issues.append(QualityIssue(
                category: .numberingGap,
                chapterID: chapter.id,
                blockID: items[0].blockID,
                chapterTitle: chapter.title,
                page: items[0].page,
                summary: "\(label)缺少起始第 1 项（直接从「\(items[0].title.prefix(12))」开始）",
                detail: "请检查是否因 OCR 漏识或误删导致开头序号缺失。"
            ))
        }
        for i in 1..<items.count {
            let prev = items[i - 1].num
            let curr = items[i].num
            if curr > prev + 1 {
                issues.append(QualityIssue(
                    category: .numberingGap,
                    chapterID: chapter.id,
                    blockID: items[i].blockID,
                    chapterTitle: chapter.title,
                    page: items[i].page,
                    summary: "\(label)跳号：从第 \(prev) 项直接跳至第 \(curr) 项",
                    detail: "位置：\(items[i].title.prefix(30))"
                ))
            }
        }
    }

    // MARK: - 5. Copyright-Page-Only Metadata Extractor (Never Trust LLM Memory!)

    struct CopyrightMetadata {
        var title: String? = nil
        var author: String? = nil
        var publisher: String? = nil
        var isbn: String? = nil
    }

    static func extractMetadataFromCopyrightPages(pageTexts: [(pageNum: Int, text: String)]) -> CopyrightMetadata {
        var meta = CopyrightMetadata()
        guard !pageTexts.isEmpty else { return meta }

        // Only inspect first 8 pages and last 4 pages (front matter / CIP / colophon / back cover)
        let maxPage = pageTexts.map(\.pageNum).max() ?? 1
        let candidatePages = pageTexts.filter { $0.pageNum <= 8 || $0.pageNum >= max(1, maxPage - 3) }

        for (_, rawText) in candidatePages {
            let text = rawText.replacingOccurrences(of: "\r", with: "\n")

            // 1. ISBN extraction (10 or 13 digit)
            if meta.isbn == nil,
               let isbn = matchFirstGroup(pattern: #"ISBN[\s：:]*([0-9Xx\-]{10,17})"#, in: text) {
                meta.isbn = isbn.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // 2. Publisher extraction strictly from copyright/CIP text
            if meta.publisher == nil {
                let pubPatterns = [
                    #"(?:出版发行|出\s*版\s*者|出\s*版\s*社|出\s*版)[：:\s]*([^\n，。,;；（）\(\)]{2,24}?(?:出版社|书局|书店|印书馆|出版公司|出版集团))"#,
                    #"([^\n\s，。,;；/／：:]{2,18}(?:大学出版社|人民出版社|古籍出版社|出版社|书局|三联书店|印书馆))"#
                ]
                for pat in pubPatterns {
                    if let pub = matchFirstGroup(pattern: pat, in: text) {
                        let cleaned = pub.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.count >= 3 && cleaned.count <= 28 {
                            meta.publisher = cleaned
                            break
                        }
                    }
                }
            }

            // 3. CIP line extraction: e.g. "波峰与波谷 / 阎步克著. — 北京：北京大学出版社"
            if let cipMatch = matchGroups(pattern: #"([^\n/／]{2,36})\s*[/／]\s*([^\n\.。]{2,20}?)(?:著|编著|编|译|主编|校注)"#, in: text),
               cipMatch.count >= 2 {
                let t = cipMatch[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let a = cipMatch[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if meta.title == nil && t.count >= 2 && !t.contains("CIP") && !t.contains("在版编目") {
                    meta.title = t
                }
                if meta.author == nil && a.count >= 2 && a.count <= 16 {
                    meta.author = a
                }
            }

            // 4. Explicit "著 者：..." or "作 者：..." on copyright page
            if meta.author == nil,
               let a = matchFirstGroup(pattern: #"(?:作\s*者|著\s*者)[：:\s]+([^\n，。,;；]{2,16})"#, in: text) {
                meta.author = a.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return meta
    }

    // MARK: - 5b. Layout-Grounded Kaiti / Quote / Letter Gate

    static func shouldAllowKaitiStyle(block: ContentBlock, aiKind: BlockKind, isFirstParagraphOfChapter: Bool) -> Bool {
        let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12 else { return false }

        // Never classify standalone date/place sign-offs (e.g. "2024年5月于北京", "二〇二三年秋记于燕园") as quote/letter
        if trimmed.count < 36 && trimmed.range(of: #"^(?:[12]\d{3}|[二〇零一三四五六七八九]{4})年.*(?:记|写|定稿|修订|于|北京|上海|广州|南京|杭州|西安|春|夏|秋|冬|月|日)"#, options: .regularExpression) != nil {
            return false
        }

        // Never misclassify the very first body paragraph of a chapter/preface as a letter unless original PDF had layout signal
        if isFirstParagraphOfChapter && !block.hasLayoutQuoteSignal {
            return false
        }

        // If original PDF had an actual layout quote signal (Kaiti/Fangsong font or block indent), allow!
        if block.hasLayoutQuoteSignal {
            return true
        }

        // Without original layout signal, only allow if it has explicit unmistakable textual structure:
        if aiKind == .kaitiLetter {
            return PDFExtractionEngine.looksLikeLetter(trimmed)
        }
        if aiKind == .kaitiQuote {
            let wrappedInQuotes = (trimmed.hasPrefix("“") && trimmed.hasSuffix("”"))
                || (trimmed.hasPrefix("「") && trimmed.hasSuffix("」"))
                || (trimmed.hasPrefix("『") && trimmed.hasSuffix("』"))
            return wrappedInQuotes && trimmed.count >= 45
        }
        return false
    }

    // MARK: - 5c. Filter Empty / Textless Image-Only Front-Matter Chapter

    static func filterEmptyFrontMatterChapters(_ chapters: [BookChapter]) -> [BookChapter] {
        guard chapters.count > 1 else { return chapters }
        return chapters.enumerated().compactMap { idx, ch in
            if idx == 0 && (ch.title == "前言 / 卷首" || ch.title == "卷首") {
                let textCharCount = ch.blocks
                    .filter { $0.kind != .image && $0.kind != .divider }
                    .reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count }
                if textCharCount < 15 && ch.footnotes.isEmpty {
                    return nil
                }
            }
            return ch
        }
    }

    // MARK: - 3b. Footnote 1-to-1 Matching Audit (Never Silently Drop Unmatched Footnotes!)

    static func auditFootnoteMatching(chapters: [BookChapter]) -> [QualityIssue] {
        var issues: [QualityIssue] = []
        guard let regex = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else { return issues }

        for ch in chapters {
            var inlineMarkers: Set<String> = []
            for blk in ch.blocks {
                let matches = regex.matches(in: blk.text, range: NSRange(blk.text.startIndex..., in: blk.text))
                for m in matches {
                    if let r = Range(m.range(at: 1), in: blk.text) {
                        inlineMarkers.insert(String(blk.text[r]))
                    }
                }
            }
            let definedMarkers = Set(ch.footnotes.map(\.marker))

            let deadRefs = inlineMarkers.subtracting(definedMarkers).sorted()
            if !deadRefs.isEmpty {
                issues.append(QualityIssue(
                    category: .footnoteMismatch,
                    chapterID: ch.id,
                    blockID: ch.blocks.first?.id,
                    chapterTitle: ch.title,
                    page: ch.blocks.first?.sourcePage,
                    summary: "存在 \(deadRefs.count) 处死链上标（正文有上标但缺底注）",
                    detail: "缺失底注编号：[\(deadRefs.joined(separator: "], ["))]"
                ))
            }

            let orphanNotes = definedMarkers.subtracting(inlineMarkers).sorted()
            if !orphanNotes.isEmpty {
                issues.append(QualityIssue(
                    category: .footnoteMismatch,
                    chapterID: ch.id,
                    blockID: ch.blocks.first?.id,
                    chapterTitle: ch.title,
                    page: ch.blocks.first?.sourcePage,
                    summary: "保留了 \(orphanNotes.count) 条未绑定正文上标的底注（未静默删除）",
                    detail: "未绑定编号：[\(orphanNotes.joined(separator: "], ["))]，请在脚注区核对。"
                ))
            }
        }
        return issues
    }

    // MARK: - 5d. PDF Metadata Blacklist & Clean Filename Fallback

    /// 过滤扫描软件/PDF 生成器自动写入的垃圾占位元数据（如 ssreader、Adobe、Acrobat、Untitled 等）
    static func sanitizePDFMetadataValue(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()

        let substringBlacklist = [
            "ssreader", "superstar", "超星", "读秀", "duxiu",
            "adobe", "acrobat", "distiller", "indesign",
            "microsoft word", "microsoft powerpoint", "wps",
            "pdffactory", "pdf factory", "foxit", "nitro pdf",
            "abbyy", "finereader", "camscanner", "扫描全能王",
            "omnipage", "ghostscript", "calibre", "z-library", "1lib", "z-lib",
            "pdg2pic", "freepic2pdf", "unipdf"
        ]
        if substringBlacklist.contains(where: { lower.contains($0) }) {
            return nil
        }

        let exactBlacklist: Set<String> = [
            "untitled", "未命名", "无标题", "document", "document1", "doc1",
            "unknown", "未知", "anonymous", "none", "null", "n/a", "default",
            "admin", "administrator", "user", "owner", "pc", "mac", "macbook",
            "lenovo", "dell", "hp", "asus", "acer", "thinkpad", "windows",
            "scan", "scanned", "image", "book", "ebook", "pdf", "text", "title", "author"
        ]
        if exactBlacklist.contains(lower) {
            return nil
        }

        if trimmed.range(of: #"^(?:[0-9_\-\.\s]+|(?:img|scan|doc|page|book|file)[_\-\s]*\d+)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return nil
        }
        if lower.hasSuffix(".pdf") || lower.hasSuffix(".doc") || lower.hasSuffix(".docx") || lower.hasSuffix(".pdg") || lower.hasSuffix(".caj") {
            return nil
        }

        return trimmed
    }

    /// 清洗 PDF 文件名作为兜底书名（移除常见下载站后缀，并尝试剥离括号中的作者）
    static func cleanFilenameForBookTitle(_ filenameWithoutExt: String) -> (title: String, author: String?) {
        var s = filenameWithoutExt.trimmingCharacters(in: .whitespacesAndNewlines)
        let noisePatterns = [
            #"\s*[\(（][^()（）]*(?:z-?lib|1lib|annas-archive|libgen|pdfdrive|超星|读秀|扫描|高清|文字版|影印|修订|精校)[^()（）]*[\)）]"#,
            #"\s*[\[【][^\]】]*(?:z-?lib|1lib|超星|读秀|扫描|高清|文字版|影印)[^\]】]*[\]】]"#,
            #"[_\-\s]*(?:扫描版|高清版|文字版|影印版|清晰版|OCR版)$"#
        ]
        for pat in noisePatterns {
            s = s.replacingOccurrences(of: pat, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        var extractedAuthor: String? = nil
        if let rx = try? NSRegularExpression(pattern: #"^(.+?)\s*[\(（]([^()（）]{2,18})[\)）]\s*$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let rTitle = Range(m.range(at: 1), in: s),
           let rAuthor = Range(m.range(at: 2), in: s) {
            let candTitle = String(s[rTitle]).trimmingCharacters(in: .whitespacesAndNewlines)
            let candAuthor = String(s[rAuthor]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candTitle.count >= 2, sanitizePDFMetadataValue(candAuthor) != nil {
                s = candTitle
                extractedAuthor = candAuthor
            }
        }
        return (s.isEmpty ? filenameWithoutExt : s, extractedAuthor)
    }

    // MARK: - 6. Strip PaddleOCR-VL / Math LaTeX Footnote Wrappers, Rare-Char \text{X} Shells & Auto Placeholder Image Captions

    /// 精准识别系统自动生成的无意义占位图注（如「第 6 页插图」「第 12 页图版」「第 3 页插图/图表」），绝不误删真实图注！
    static func isAutoPlaceholderImageCaption(_ caption: String?) -> Bool {
        guard let raw = caption?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        return raw.range(of: #"^第\s*\d+\s*页\s*(?:插图|图版|图表)(?:\s*/\s*(?:插图|图版|图表))?$"#, options: .regularExpression) != nil
    }

    static func cleanPaddleLaTeXFootnotes(_ text: String) -> String {
        guard text.contains("$") || text.contains("^") || text.contains("\\") || text.contains("<sup") else {
            return text
        }
        var s = text

        // 1. Unwrap LaTeX superscripts around ALREADY-tokenized [[fn:N]] (e.g. "$ ^{ [[fn:2]] } $", "$^{\text{[[fn:2]]}}$", "^{[[fn:2]]}", "$[[fn:2]]$")
        let alreadyTokenizedPatterns: [(String, String)] = [
            (#"\$\s*\^?\s*\{\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?(\[\[fn:[^\]]+\]\])\s*\}?\s*\}\s*\$"#, "$1"),
            (#"\$\s*\^?\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?(\[\[fn:[^\]]+\]\])\s*\}?\s*\$"#, "$1"),
            (#"\^\s*\{\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?(\[\[fn:[^\]]+\]\])\s*\}?\s*\}"#, "$1"),
            (#"\$\s*\^\s*\{\s*(\[\[fn:[^\]]+\]\])"#, "$1"),
            (#"(\[\[fn:[^\]]+\]\])\s*\}\s*\$"#, "$1")
        ]
        for (pat, tmpl) in alreadyTokenizedPatterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: tmpl)
            }
        }

        // 2. Convert raw PaddleOCR-VL LaTeX superscript footnote markers into clean [[fn:N]]
        let rawLatexFnPatterns: [String] = [
            #"\$\s*\^\s*\{\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?[\[\(（〔【]?\s*([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳]|\d{1,3})\s*[\]\)）〕】]?\s*\}?\s*\}\s*\$"#,
            #"\$\s*\^\s*([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳]|\d{1,3})\s*\$"#,
            #"\$\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?[\[\(（〔【]\s*([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳]|\d{1,3})\s*[\]\)）〕】]\s*\}?\s*\$"#,
            #"\$\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳])\s*\}?\s*\$"#,
            #"<sup[^>]*>\s*[\[\(（〔【]?\s*([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳]|\d{1,3})\s*[\]\)）〕】]?\s*</sup>"#
        ]
        for pat in rawLatexFnPatterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                let matches = rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed()
                for m in matches {
                    guard let fullR = Range(m.range, in: s),
                          let numR = Range(m.range(at: 1), in: s) else { continue }
                    let marker = PDFExtractionEngine.normalizeCircledNumber(String(s[numR]))
                    s.replaceSubrange(fullR, with: "[[fn:\(marker)]]")
                }
            }
        }

        // 3. LaTeX 纯文本脱壳：剥离 OCR 对生僻字/汉字输出的 $ \text{X} $、$\mathrm{X}$、\text{X} 等外壳（如 $ \text{赉} $ -> 赉）
        let plainTextShellPatterns: [(String, String)] = [
            (#"\$\$?\s*\\(?:text|textrm|textsf|texttt|textit|textbf|mathrm|mathbf|mathit|operatorname|rm|bf|it|mbox|hbox)\s*\{\s*([^{}$]{1,48}?)\s*\}\s*\$\$?"#, "$1"),
            (#"\\(?:text|textrm|textsf|texttt|textit|textbf|mathrm|mathbf|mbox|hbox)\s*\{\s*([^{}$]{1,48}?)\s*\}"#, "$1"),
            (#"\$\s*([\u{3400}-\u{9FFF}\u{F900}-\u{FAFF}\u{20000}-\u{2FA1F}]{1,12})\s*\$"#, "$1")
        ]
        for (pat, tmpl) in plainTextShellPatterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: tmpl)
            }
        }

        // 4. Clean empty or spacing-only LaTeX artifacts ($^{}$, $\,$, $\;$, $ $)
        let emptyPatterns = [
            #"\$\s*\^\s*\{\s*\}\s*\$"#,
            #"\$\s*\\[,;:!]\s*\$"#,
            #"\$\s*\\(?:quad|qquad|enspace|thinspace)\s*\$"#,
            #"\$\s+\$"#
        ]
        for pat in emptyPatterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            }
        }

        return s
    }

    // MARK: - Unified Book Post-Processor

    static func postProcessChapters(
        _ rawChapters: [BookChapter],
        existingIssues: [QualityIssue] = []
    ) -> (chapters: [BookChapter], issues: [QualityIssue]) {
        var issues = existingIssues
        var cleanedChapters = filterEmptyFrontMatterChapters(rawChapters)

        for cIdx in cleanedChapters.indices {
            // 0. Strip any PaddleOCR-VL LaTeX footnote wrappers & auto placeholder image captions
            cleanedChapters[cIdx].title = cleanPaddleLaTeXFootnotes(cleanedChapters[cIdx].title)
            for bIdx in cleanedChapters[cIdx].blocks.indices {
                if cleanedChapters[cIdx].blocks[bIdx].kind == .image {
                    if isAutoPlaceholderImageCaption(cleanedChapters[cIdx].blocks[bIdx].imageCaption) {
                        cleanedChapters[cIdx].blocks[bIdx].imageCaption = nil
                    }
                    continue
                }
                guard cleanedChapters[cIdx].blocks[bIdx].kind != .divider else { continue }
                cleanedChapters[cIdx].blocks[bIdx].text = cleanPaddleLaTeXFootnotes(cleanedChapters[cIdx].blocks[bIdx].text)
            }
            for fIdx in cleanedChapters[cIdx].footnotes.indices {
                cleanedChapters[cIdx].footnotes[fIdx].text = cleanPaddleLaTeXFootnotes(cleanedChapters[cIdx].footnotes[fIdx].text)
            }

            // 1. Clean chapter title (reduplication + dot normalization)
            let (cleanTitle, titleFixed) = cleanHeading(cleanedChapters[cIdx].title)
            if titleFixed {
                issues.append(QualityIssue(
                    category: .deduped,
                    chapterID: cleanedChapters[cIdx].id,
                    blockID: cleanedChapters[cIdx].blocks.first?.id,
                    chapterTitle: cleanTitle,
                    page: cleanedChapters[cIdx].blocks.first?.sourcePage,
                    summary: "标题规范/去叠词：\(cleanedChapters[cIdx].title) → \(cleanTitle)"
                ))
                cleanedChapters[cIdx].title = cleanTitle
            }

            // 2. Deduplicate adjacent overlapping blocks
            let (dedupedBlocks, dedupIssues) = deduplicateAdjacentBlocks(
                cleanedChapters[cIdx].blocks,
                chapterID: cleanedChapters[cIdx].id,
                chapterTitle: cleanedChapters[cIdx].title
            )
            issues.append(contentsOf: dedupIssues)

            // 2b. English book normalization (multi-line chapter title merge, drop-cap stitch, TOC dot-leader filter)
            let (enNormalizedBlocks, _) = normalizeEnglishBookBlocks(dedupedBlocks)

            // 2c. Deterministically stitch cross-page & mid-sentence broken paragraphs (idempotent)
            let (stitchedBlocks, _) = stitchBrokenParagraphs(enNormalizedBlocks)

            // 3. Apply Chinese academic high-frequency OCR rule layer to blocks & footnotes
            var finalBlocks = stitchedBlocks
            var chapterRuleHits = 0
            var chapterRuleSamples: [String] = []
            for bIdx in finalBlocks.indices {
                let isH = (finalBlocks[bIdx].kind == .heading1 || finalBlocks[bIdx].kind == .heading2 || finalBlocks[bIdx].kind == .heading3)
                guard finalBlocks[bIdx].kind != .image && finalBlocks[bIdx].kind != .table && finalBlocks[bIdx].kind != .divider else { continue }
                let (fixedText, hits, samples) = applyAcademicOCRRules(finalBlocks[bIdx].text, isHeading: isH)
                if hits > 0 {
                    finalBlocks[bIdx].text = fixedText
                    chapterRuleHits += hits
                    for s in samples where !chapterRuleSamples.contains(s) && chapterRuleSamples.count < 5 {
                        chapterRuleSamples.append(s)
                    }
                }
            }
            for fIdx in cleanedChapters[cIdx].footnotes.indices {
                let (fixedFn, hits, samples) = applyAcademicOCRRules(cleanedChapters[cIdx].footnotes[fIdx].text, isHeading: false)
                if hits > 0 {
                    cleanedChapters[cIdx].footnotes[fIdx].text = fixedFn
                    chapterRuleHits += hits
                    for s in samples where !chapterRuleSamples.contains(s) && chapterRuleSamples.count < 5 {
                        chapterRuleSamples.append(s)
                    }
                }
            }
            if chapterRuleHits > 0 {
                issues.append(QualityIssue(
                    category: .ocrRuleFixed,
                    chapterID: cleanedChapters[cIdx].id,
                    blockID: finalBlocks.first?.id,
                    chapterTitle: cleanedChapters[cIdx].title,
                    page: finalBlocks.first?.sourcePage,
                    summary: "学术词表自动修正 \(chapterRuleHits) 处高频形近错字",
                    detail: chapterRuleSamples.joined(separator: "、")
                ))
            }
            cleanedChapters[cIdx].blocks = finalBlocks
        }

        // 4. Footnote 1-to-1 matching audit + Numbering continuity audit
        issues.append(contentsOf: auditFootnoteMatching(chapters: cleanedChapters))
        issues.append(contentsOf: auditNumberingContinuity(chapters: cleanedChapters))

        return (cleanedChapters, issues)
    }

    // MARK: - 7. Quote-Safe 3–4 Sentence Paragraph Reflow (Zero Text Loss, Closing Quote Never Split)

    /// 将正文拆分为“引号内绝不断开”的完整句子列表；任何在后引号之前的句子都会与前文绑定为原子单元。
    static func splitIntoQuoteSafeSentences(_ text: String) -> [String] {
        let chars = Array(text)
        guard !chars.isEmpty else { return [] }

        let openToClose: [Character: Character] = [
            "“": "”", "‘": "’", "「": "」", "『": "』", "（": "）", "(": ")", "《": "》"
        ]
        let closeSet: Set<Character> = ["”", "’", "」", "』", "）", ")", "》"]
        let sentenceStops: Set<Character> = ["。", "！", "？", "!", "?"]

        var sentences: [String] = []
        var buffer: [Character] = []
        var quoteStack: [Character] = []
        var inStraightDoubleQuote = false
        var sawStopInsideCurrentQuote = false

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            buffer.append(ch)

            // Keep [[fn:...]] intact as part of current sentence
            if ch == "[", i + 4 < chars.count,
               chars[i + 1] == "[", chars[i + 2] == "f", chars[i + 3] == "n", chars[i + 4] == ":" {
                var j = i + 5
                while j + 1 < chars.count {
                    buffer.append(chars[j])
                    if chars[j] == "]" && chars[j + 1] == "]" {
                        buffer.append(chars[j + 1])
                        j += 2
                        break
                    }
                    j += 1
                }
                i = j
                continue
            }

            if ch == "\"" {
                inStraightDoubleQuote.toggle()
                if !inStraightDoubleQuote && quoteStack.isEmpty && sawStopInsideCurrentQuote {
                    sawStopInsideCurrentQuote = false
                    i = consumeTrailingFootnotesAndWhitespace(chars: chars, from: i + 1, into: &buffer)
                    flushSentence(&buffer, into: &sentences)
                    continue
                }
                i += 1
                continue
            }

            if let expectedClose = openToClose[ch] {
                quoteStack.append(expectedClose)
                i += 1
                continue
            }

            if closeSet.contains(ch) {
                if let lastIdx = quoteStack.lastIndex(of: ch) {
                    quoteStack.removeSubrange(lastIdx..<quoteStack.count)
                }
                if quoteStack.isEmpty && !inStraightDoubleQuote && sawStopInsideCurrentQuote {
                    sawStopInsideCurrentQuote = false
                    i = consumeTrailingFootnotesAndWhitespace(chars: chars, from: i + 1, into: &buffer)
                    flushSentence(&buffer, into: &sentences)
                    continue
                }
                i += 1
                continue
            }

            let isInsideQuote = !quoteStack.isEmpty || inStraightDoubleQuote
            let isStop: Bool = {
                if sentenceStops.contains(ch) { return true }
                if ch == "." {
                    let prevIsDigit = i > 0 && chars[i - 1].isNumber
                    let nextIsDigit = (i + 1 < chars.count) && chars[i + 1].isNumber
                    let nextIsDot = (i + 1 < chars.count) && chars[i + 1] == "."
                    let prevIsDot = i > 0 && chars[i - 1] == "."
                    return !prevIsDigit && !nextIsDigit && !nextIsDot && !prevIsDot
                }
                return false
            }()

            if isStop {
                if isInsideQuote {
                    sawStopInsideCurrentQuote = true
                    i += 1
                    continue
                } else {
                    var nextIdx = i + 1
                    while nextIdx < chars.count && (sentenceStops.contains(chars[nextIdx]) || chars[nextIdx] == "…") {
                        buffer.append(chars[nextIdx])
                        nextIdx += 1
                    }
                    nextIdx = consumeTrailingFootnotesAndWhitespace(chars: chars, from: nextIdx, into: &buffer)
                    flushSentence(&buffer, into: &sentences)
                    i = nextIdx
                    continue
                }
            }

            i += 1
        }

        flushSentence(&buffer, into: &sentences)
        return sentences
    }

    private static func consumeTrailingFootnotesAndWhitespace(chars: [Character], from start: Int, into buffer: inout [Character]) -> Int {
        var idx = start
        while idx < chars.count {
            if chars[idx] == "[", idx + 4 < chars.count,
               chars[idx + 1] == "[", chars[idx + 2] == "f", chars[idx + 3] == "n", chars[idx + 4] == ":" {
                var j = idx
                while j + 1 < chars.count {
                    buffer.append(chars[j])
                    if chars[j] == "]" && chars[j + 1] == "]" {
                        buffer.append(chars[j + 1])
                        j += 2
                        break
                    }
                    j += 1
                }
                idx = j
            } else {
                break
            }
        }
        return idx
    }

    private static func flushSentence(_ buffer: inout [Character], into sentences: inout [String]) {
        let s = String(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty {
            sentences.append(s)
        }
        buffer.removeAll(keepingCapacity: true)
    }

    /// 将长正文按约 3–4 个完整句子重新分段（引号内绝不断开，保留后引号之前全部内容在同一段）。
    static func reflowBlocksTo3to4Sentences(_ blocks: [ContentBlock]) -> (blocks: [ContentBlock], splitSourceCount: Int, createdCount: Int) {
        var result: [ContentBlock] = []
        var splitSourceCount = 0
        var createdCount = 0

        for block in blocks {
            guard block.kind == .paragraph else {
                result.append(block)
                continue
            }

            let sentences = splitIntoQuoteSafeSentences(block.text)
            guard sentences.count >= 5 else {
                result.append(block)
                continue
            }

            let n = sentences.count
            let groupCount = Int(ceil(Double(n) / 4.0))
            let baseSize = n / groupCount
            let extra = n % groupCount

            var cursor = 0
            var newPieces: [ContentBlock] = []
            for g in 0..<groupCount {
                let take = baseSize + (g < extra ? 1 : 0)
                let slice = sentences[cursor..<min(n, cursor + take)].joined()
                cursor += take
                if !slice.isEmpty {
                    newPieces.append(ContentBlock(
                        kind: .paragraph,
                        text: slice,
                        sourcePage: block.sourcePage,
                        isFromOCR: block.isFromOCR,
                        autoTagNote: "3–4句分段",
                        hasLayoutQuoteSignal: block.hasLayoutQuoteSignal
                    ))
                }
            }

            if newPieces.count > 1 {
                splitSourceCount += 1
                createdCount += newPieces.count
                result.append(contentsOf: newPieces)
            } else {
                result.append(block)
            }
        }

        return (result, splitSourceCount, createdCount)
    }

    // MARK: - Regex Helpers

    private static func matchFirstGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func matchGroups(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2 else { return nil }
        var out: [String] = []
        for i in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: i), in: text) {
                out.append(String(text[r]))
            }
        }
        return out
    }
}
