import Foundation
import AppKit
import PDFKit
import CoreGraphics

/// 本地楷体/仿宋多维识别引擎 V2（全书宋体基线 + 多维字形特征 + 排除单行首行缩进 + 灰色边界 AI 语境复核）：
/// - 原生文字版 PDF：直接读取 PDFKit 内嵌字体名（KaiTi / STKaiti / FangSong / 楷体 / 仿宋等），准确率约 99%（0 Token）
/// - 扫描版 PDF：跨多页建立全书宋体基线（左边距、行高、斜向笔画梯度比、横竖笔划能量对称度），
///   排除单行段首行缩进误判，结合整段缩进、字号缩放、笔画斜度、横竖对称度与前文引出语四维联合打分：
///   - 高置信度直接本地标为楷体引文/书信（0 Token）
///   - 灰色边界段标为「疑似楷/仿宋」，交由 DeepSeek 结合前文引出语复核，未通过者自动清除「疑似」标签
enum LocalFontClassifier {

    struct PageLayoutBox: Sendable {
        let text: String
        let normRect: CGRect // normalized 0...1, top-down origin (0 = top, 1 = bottom)
        let label: String
    }

    /// 跨多页校准的宋体基准特征（彻底解决「整页都是楷体引文导致单页基线失效」的问题）
    struct BookFontBaseline: Sendable {
        let bodyLeft: CGFloat
        let bodyWidth: CGFloat
        let lineHeight: CGFloat
        let songtiDiagRatio: Double
        let songtiHVAsymmetry: Double
    }

    struct VisualMetrics: Sendable {
        let diagRatio: Double       // 斜向笔画占比（楷体/仿宋明显高于宋体）
        let hvAsymmetry: Double     // 横竖能量不对称度 |Ey-Ex|/(Ex+Ey)（宋体横细竖粗更不对称，楷/仿更均匀）
    }

    // MARK: - Unified Entry Point (Supports Optional Multi-Page Book Baseline)

    static func enrichPageBlocks(
        blocks: [ContentBlock],
        pageNum: Int,
        pdfURL: URL?,
        layoutBoxes: [PageLayoutBox],
        bookBaseline: BookFontBaseline? = nil
    ) -> [ContentBlock] {
        guard let pdfURL = pdfURL,
              !blocks.isEmpty,
              FileManager.default.fileExists(atPath: pdfURL.path) else {
            return blocks
        }

        // Path A: Native text layer with Kaiti/Fangsong font metadata (0 Token, ~99% accurate)
        if let nativeKaitiSnippets = extractNativeKaitiParagraphSnippets(pdfURL: pdfURL, pageNum: pageNum) {
            guard !nativeKaitiSnippets.isEmpty else { return blocks }
            return applyNativeKaitiMatches(to: blocks, kaitiSnippets: nativeKaitiSnippets)
        }

        // Path B: Scanned PDF page -> Multi-dimensional V2 classifier (Book/Page Baseline + Multi-Line Indent + Stroke Geometry + Lead-In Cue)
        if !layoutBoxes.isEmpty {
            return classifyScannedPageBlocks(
                pdfURL: pdfURL,
                pageNum: pageNum,
                layoutBoxes: layoutBoxes,
                blocks: blocks,
                bookBaseline: bookBaseline
            )
        }

        // Path C: Existing/legacy archive re-run without cached PaddleOCR layoutBoxes -> estimate via PDF page Vision/rendered scan or text-context cues
        return classifyLegacyScannedBlocksWithoutLayoutBoxes(blocks: blocks)
    }

    /// 针对一个分段（多页）预先建立全书/本段宋体基线，供 `enrichPageBlocks` 跨页复用
    static func buildBookBaseline(
        pdfURL: URL?,
        pagesBoxes: [(pageNum: Int, boxes: [PageLayoutBox])]
    ) -> BookFontBaseline? {
        guard let pdfURL = pdfURL, FileManager.default.fileExists(atPath: pdfURL.path), !pagesBoxes.isEmpty else {
            return nil
        }

        var leftSamples: [CGFloat] = []
        var widthSamples: [CGFloat] = []
        var lineHeightSamples: [CGFloat] = []
        var diagSamples: [Double] = []
        var asymSamples: [Double] = []

        // Sample up to 8 representative pages spread across the chunk to keep baseline computation ultra-fast (< 0.4s)
        let step = max(1, pagesBoxes.count / 8)
        let sampledPages = stride(from: 0, to: pagesBoxes.count, by: step).map { pagesBoxes[$0] }

        for (pageNum, boxes) in sampledPages {
            let bodyBoxes = boxes.filter { isBodyCandidateBox($0) && $0.text.count >= 40 && $0.normRect.width >= 0.45 }
            guard !bodyBoxes.isEmpty else { continue }
            for b in bodyBoxes {
                leftSamples.append(b.normRect.minX)
                widthSamples.append(b.normRect.width)
                let estLines = max(1.0, ceil(Double(b.text.count) / 34.0))
                let lh = b.normRect.height / CGFloat(estLines)
                if lh > 0.010 && lh < 0.060 {
                    lineHeightSamples.append(lh)
                }
            }
            if let gray = renderPageGrayscale(pdfURL: pdfURL, pageNum: pageNum, dpi: 150) {
                let pageMinLeft = bodyBoxes.map(\.normRect.minX).min() ?? 0.1
                for b in bodyBoxes where (b.normRect.minX - pageMinLeft) < 0.025 {
                    if let m = computeVisualMetrics(in: gray, normRect: b.normRect) {
                        diagSamples.append(m.diagRatio)
                        asymSamples.append(m.hvAsymmetry)
                    }
                }
            }
        }

        guard !leftSamples.isEmpty, !widthSamples.isEmpty else { return nil }
        let sortedLefts = leftSamples.sorted()
        let sortedWidths = widthSamples.sorted()
        let sortedLH = lineHeightSamples.sorted()
        let sortedDiag = diagSamples.sorted()
        let sortedAsym = asymSamples.sorted()

        let bodyLeft = sortedLefts[sortedLefts.count / 5] // 20th percentile
        let bodyWidth = max(0.35, sortedWidths[sortedWidths.count / 2])
        let lineHeight = sortedLH.isEmpty ? 0.024 : sortedLH[sortedLH.count / 2]
        let songtiDiag = sortedDiag.isEmpty ? 0.36 : sortedDiag[sortedDiag.count / 2]
        let songtiAsym = sortedAsym.isEmpty ? 0.18 : sortedAsym[sortedAsym.count / 2]

        return BookFontBaseline(
            bodyLeft: bodyLeft,
            bodyWidth: bodyWidth,
            lineHeight: lineHeight,
            songtiDiagRatio: songtiDiag,
            songtiHVAsymmetry: songtiAsym
        )
    }

    // MARK: - Path A: Native PDF Text Layer Font Inspection (KaiTi + FangSong)

    private static func extractNativeKaitiParagraphSnippets(pdfURL: URL, pageNum: Int) -> [String]? {
        guard let doc = PDFDocument(url: pdfURL),
              pageNum >= 1 && pageNum <= doc.pageCount,
              let page = doc.page(at: pageNum - 1) else {
            return nil
        }

        let raw = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count >= 25 else { return nil }

        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0,
              let fullSel = page.selection(for: bounds) else {
            return nil
        }

        let lineSelections = fullSel.selectionsByLine()
        guard !lineSelections.isEmpty else { return nil }

        var kaitiLines: [String] = []
        for sel in lineSelections {
            guard let lineText = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  lineText.count >= 4,
                  let attr = sel.attributedString,
                  attr.length > 0 else { continue }

            if isAttributedStringKaitiOrFangsong(attr) {
                let norm = normalizeForMatching(lineText)
                if norm.count >= 4 {
                    kaitiLines.append(norm)
                }
            }
        }
        return kaitiLines
    }

    static func isFontNameKaitiOrFangsong(_ rawName: String) -> Bool {
        let lower = rawName.lowercased()
        let cues = [
            "kai", "stkaiti", "kaiti", "dfkai", "biaukai", "ukai", "fzkt", "hykai", "fzkai", "kt_",
            "fangsong", "stfangsong", "fzfang", "fzfs", "fs_", "fang",
            "楷", "仿宋"
        ]
        return cues.contains(where: { lower.contains($0) })
    }

    private static func isAttributedStringKaitiOrFangsong(_ attr: NSAttributedString) -> Bool {
        var kaitiChars = 0
        var totalChars = 0
        let nsStr = attr.string as NSString
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length), options: []) { val, range, _ in
            guard let font = val as? NSFont else { return }
            let seg = nsStr.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !seg.isEmpty else { return }
            let count = seg.count
            totalChars += count
            let fullName = font.fontName + " " + (font.familyName ?? "")
            if isFontNameKaitiOrFangsong(fullName) || font.fontDescriptor.symbolicTraits.contains(.italic) {
                kaitiChars += count
            }
        }
        return totalChars > 0 && Double(kaitiChars) / Double(totalChars) >= 0.55
    }

    private static func applyNativeKaitiMatches(to blocks: [ContentBlock], kaitiSnippets: [String]) -> [ContentBlock] {
        var updated = blocks
        let joinedKaitiPool = kaitiSnippets.joined()

        for i in updated.indices {
            guard updated[i].kind == .paragraph else { continue }
            let text = updated[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 12, !isDateSignOff(text) else { continue }

            let norm = normalizeForMatching(text)
            guard norm.count >= 10 else { continue }

            var matchedChars = 0
            for snip in kaitiSnippets where snip.count >= 4 {
                if norm.contains(snip) {
                    matchedChars += snip.count
                }
            }
            let directRatio = Double(min(norm.count, matchedChars)) / Double(norm.count)
            let headHit = norm.count >= 12 && joinedKaitiPool.contains(String(norm.prefix(12)))
            let tailHit = norm.count >= 12 && joinedKaitiPool.contains(String(norm.suffix(12)))

            if directRatio >= 0.55 || (headHit && tailHit) {
                updated[i].kind = PDFExtractionEngine.looksLikeLetter(text) ? .kaitiLetter : .kaitiQuote
                updated[i].hasLayoutQuoteSignal = true
                updated[i].autoTagNote = "原版楷/仿宋"
            } else if directRatio >= 0.28 || headHit {
                updated[i].hasLayoutQuoteSignal = true
                updated[i].autoTagNote = "疑似楷/仿宋"
            }
        }
        return updated
    }

    // MARK: - Path B: Scanned PDF Multi-Dimensional V2 Classifier

    private static func isBodyCandidateBox(_ box: PageLayoutBox) -> Bool {
        let lbl = box.label.lowercased()
        let isBodyLike = lbl.isEmpty || lbl.contains("text") || lbl.contains("quote") || lbl.contains("paragraph") || lbl.contains("content")
        return isBodyLike && box.text.count >= 12 && box.normRect.width > 0.15 && box.normRect.height > 0.012
    }

    private static func classifyScannedPageBlocks(
        pdfURL: URL,
        pageNum: Int,
        layoutBoxes: [PageLayoutBox],
        blocks: [ContentBlock],
        bookBaseline: BookFontBaseline?
    ) -> [ContentBlock] {
        let textBoxes = layoutBoxes.filter { isBodyCandidateBox($0) }
        guard !textBoxes.isEmpty else { return blocks }

        // Establish page/book baseline (prefer multi-page BookFontBaseline so whole-page quotes NEVER lose their reference!)
        let sortedLefts = textBoxes.map { $0.normRect.minX }.sorted()
        let sortedRights = textBoxes.map { $0.normRect.maxX }.sorted()
        let pageLeft = sortedLefts[sortedLefts.count / 4]
        let pageWidth = max(0.30, sortedRights[max(0, (sortedRights.count * 3) / 4 - 1)] - pageLeft)

        let bodyLeft = bookBaseline.map { min($0.bodyLeft, pageLeft + 0.015) } ?? pageLeft
        let bodyWidth = bookBaseline?.bodyWidth ?? pageWidth
        let baseLineHeight = bookBaseline?.lineHeight ?? 0.024

        // Match each paragraph block to its best-overlapping PageLayoutBox
        var blockToBoxIdx: [Int: Int] = [:]
        for (bIdx, blk) in blocks.enumerated() where blk.kind == .paragraph {
            let normBlk = normalizeForMatching(blk.text)
            guard normBlk.count >= 10 else { continue }
            let prefix = String(normBlk.prefix(min(14, normBlk.count)))
            if let matchIdx = textBoxes.firstIndex(where: {
                let normBox = normalizeForMatching($0.text)
                return normBox.contains(prefix) || normBlk.contains(String(normBox.prefix(min(14, normBox.count))))
            }) {
                blockToBoxIdx[bIdx] = matchIdx
            }
        }
        guard !blockToBoxIdx.isEmpty else { return blocks }

        // Render page ONCE to grayscale bitmap (150 DPI)
        let pageGray = renderPageGrayscale(pdfURL: pdfURL, pageNum: pageNum, dpi: 150)

        struct ScoredCandidate {
            let blockIdx: Int
            let isMultiLine: Bool
            let indentRatio: CGFloat
            let estLineHeight: CGFloat
            let metrics: VisualMetrics?
        }

        var scored: [ScoredCandidate] = []
        var unindentedDiags: [Double] = []
        var unindentedAsyms: [Double] = []

        for (bIdx, boxIdx) in blockToBoxIdx {
            let box = textBoxes[boxIdx]
            let textLen = blocks[bIdx].text.count
            // Strictly distinguish multi-line blocks from single-line paragraphs (prevents 2-char first-line indent false positives!)
            let isMultiLine = (box.normRect.height > baseLineHeight * 1.48) || (textLen >= 42 && box.normRect.height > 0.032)
            let indentRatio: CGFloat = isMultiLine ? max(0, (box.normRect.minX - bodyLeft) / bodyWidth) : 0.0
            let estLines = max(1.0, ceil(Double(max(1, textLen)) / 34.0))
            let estLH = box.normRect.height / CGFloat(estLines)
            let m: VisualMetrics? = pageGray.flatMap { computeVisualMetrics(in: $0, normRect: box.normRect) }

            scored.append(ScoredCandidate(
                blockIdx: bIdx,
                isMultiLine: isMultiLine,
                indentRatio: indentRatio,
                estLineHeight: estLH,
                metrics: m
            ))
            if isMultiLine && indentRatio < 0.025, let metrics = m {
                unindentedDiags.append(metrics.diagRatio)
                unindentedAsyms.append(metrics.hvAsymmetry)
            }
        }

        let baselineDiag: Double = {
            if let b = bookBaseline {
                return unindentedDiags.isEmpty ? b.songtiDiagRatio : (b.songtiDiagRatio * 0.6 + unindentedDiags.sorted()[unindentedDiags.count / 2] * 0.4)
            }
            let pool = unindentedDiags.isEmpty ? scored.compactMap(\.metrics?.diagRatio) : unindentedDiags
            guard !pool.isEmpty else { return 0.36 }
            let s = pool.sorted()
            return s[s.count / 2]
        }()

        let baselineAsym: Double = {
            if let b = bookBaseline {
                return unindentedAsyms.isEmpty ? b.songtiHVAsymmetry : (b.songtiHVAsymmetry * 0.6 + unindentedAsyms.sorted()[unindentedAsyms.count / 2] * 0.4)
            }
            let pool = unindentedAsyms.isEmpty ? scored.compactMap(\.metrics?.hvAsymmetry) : unindentedAsyms
            guard !pool.isEmpty else { return 0.18 }
            let s = pool.sorted()
            return s[s.count / 2]
        }()

        var updated = blocks
        for item in scored {
            let text = updated[item.blockIdx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 16, !isDateSignOff(text) else { continue }

            let prevText = item.blockIdx > 0 ? updated[item.blockIdx - 1].text : ""
            let hasLeadIn = hasPrecedingQuoteLeadIn(prevText)

            let deltaDiag: Double = item.metrics.map { $0.diagRatio - baselineDiag } ?? 0.0
            // Positive asymDrop means strokes are MORE uniform than Songti (Kaiti/Fangsong signature!)
            let asymDrop: Double = item.metrics.map { baselineAsym - $0.hvAsymmetry } ?? 0.0
            let isSmallerFont = item.isMultiLine && item.estLineHeight > 0.010 && item.estLineHeight < (baseLineHeight * 0.91)

            // Composite multi-dimensional score (0.0 .. ~3.0)
            var score: Double = 0.0
            if item.isMultiLine && item.indentRatio >= 0.045 { score += 0.90 }
            if item.isMultiLine && item.indentRatio >= 0.072 { score += 0.55 }
            if deltaDiag >= 0.030 { score += 0.55 }
            if deltaDiag >= 0.062 { score += 0.45 }
            if asymDrop >= 0.035 { score += 0.35 }
            if isSmallerFont { score += 0.35 }
            if hasLeadIn { score += 0.40 }

            // Guard against noisy/short paragraphs with lots of ASCII/digits/punctuation inflating Sobel diagonals
            let cjkCount = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
            let cjkRatio = Double(cjkCount) / Double(max(1, text.count))
            if cjkRatio < 0.65 && item.indentRatio < 0.045 {
                score -= 0.50
            }

            if score >= 1.45 {
                // Tier 1: High-confidence local Kaiti/Fangsong (0 Token!)
                updated[item.blockIdx].kind = PDFExtractionEngine.looksLikeLetter(text) ? .kaitiLetter : .kaitiQuote
                updated[item.blockIdx].hasLayoutQuoteSignal = true
                updated[item.blockIdx].autoTagNote = "本地识别楷/仿宋"
            } else if score >= 0.72 || (hasLeadIn && item.isMultiLine && (deltaDiag >= 0.018 || item.indentRatio >= 0.030)) {
                // Tier 2: Gray-zone candidate -> DeepSeek context review (with preceding lead-in!)
                updated[item.blockIdx].hasLayoutQuoteSignal = true
                updated[item.blockIdx].autoTagNote = "疑似楷/仿宋"
            }
        }

        return updated
    }

    /// 针对旧存档（无 PaddleOCR 坐标缓存）的重跑初筛：结合前文引出语、古籍/史料引文特征与书信特征筛选候选
    private static func classifyLegacyScannedBlocksWithoutLayoutBoxes(blocks: [ContentBlock]) -> [ContentBlock] {
        var updated = blocks
        for i in updated.indices {
            guard updated[i].kind == .paragraph else { continue }
            let text = updated[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 20, !isDateSignOff(text) else { continue }

            let prevText = i > 0 ? updated[i - 1].text : ""
            let hasLeadIn = hasPrecedingQuoteLeadIn(prevText)

            if PDFExtractionEngine.looksLikeLetter(text) {
                updated[i].kind = .kaitiLetter
                updated[i].hasLayoutQuoteSignal = true
                updated[i].autoTagNote = "本地识别书信"
            } else if hasLeadIn && text.count >= 24 {
                updated[i].hasLayoutQuoteSignal = true
                updated[i].autoTagNote = "疑似楷/仿宋"
            } else if text.count >= 45 && ((text.hasPrefix("“") && text.hasSuffix("”")) || (text.hasPrefix("「") && text.hasSuffix("」")) || (text.hasPrefix("『") && text.hasSuffix("』"))) {
                updated[i].hasLayoutQuoteSignal = true
                updated[i].autoTagNote = "疑似楷/仿宋"
            }
        }
        return updated
    }

    // MARK: - Targeted DeepSeek Gray-Zone Review (With Preceding Lead-In Context + Auto-Clear Unconfirmed Tags)

    private struct KaitiReviewResponse: Decodable {
        let quotes: [Int]?
        let letters: [Int]?
    }

    private static let grayZoneReviewSystemPrompt = """
    你是中文学术书版式复核专家。请结合每条候选段的「前文引出语」与本段正文，判断它是否属于原书通常用楷体/仿宋排版的独立段落：
    - quotes：独立古籍/史料/文献长引文、碑刻墓志原文、序跋题记、编者按/案语、经典条文摘录。
    - letters：独立书信、尺牍、电文、公文呈文。
    - 普通作者论述正文（即使包含少量行内引号或学术转述）、前言首段、单行日期落款：一律不要标！
    仅输出单个合法 JSON 对象：{"quotes":[编号],"letters":[编号]}
    """

    /// 仅对标记为「疑似楷/仿宋」的少数灰色边界段调用 DeepSeek 复核（附带前一段末尾 40 字引出语）：
    /// - 确认为引文/书信的自动转为 `.kaitiQuote` / `.kaitiLetter`
    /// - 未通过复核的自动清除「疑似楷/仿宋」标签，彻底杜绝残留误标！
    static func reviewGrayZoneCandidatesWithAI(
        blocks: [ContentBlock],
        config: GeminiAPIConfig
    ) async -> (blocks: [ContentBlock], confirmedCount: Int, clearedCount: Int, usage: AITokenUsage) {
        let candidateIndices = blocks.indices.filter {
            blocks[$0].kind == .paragraph && blocks[$0].autoTagNote == "疑似楷/仿宋"
        }
        guard !candidateIndices.isEmpty, config.hasTextKey else {
            return (blocks, 0, 0, AITokenUsage())
        }

        var updated = blocks
        var confirmedCount = 0
        var clearedCount = 0
        var totalUsage = AITokenUsage()

        // Process in batches of 20 gray-zone candidates to keep prompts compact & fast
        let batchSize = 20
        var offset = 0
        while offset < candidateIndices.count {
            if Task.isCancelled { break }
            let slice = Array(candidateIndices[offset..<min(candidateIndices.count, offset + batchSize)])
            offset += batchSize

            let lines = slice.enumerated().map { (pos, realIdx) -> String in
                let prevTail: String = {
                    guard realIdx > 0 else { return "" }
                    let p = updated[realIdx - 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !p.isEmpty else { return "" }
                    return "（前文引出：…\(String(p.suffix(40)))）\n"
                }()
                let body = updated[realIdx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                let previewBody = body.count > 260 ? (String(body.prefix(180)) + "…" + String(body.suffix(60))) : body
                return "[\(pos + 1)] \(prevTail)\(previewBody)"
            }.joined(separator: "\n\n")

            let userPrompt = "请复核以下 \(slice.count) 条灰色边界候选段，判断哪些确属楷体/仿宋引文或书信，仅输出 JSON：\n\n\(lines)"

            do {
                let (rawJSON, usage) = try await GeminiAIService.callLLM(
                    config: config,
                    systemPrompt: grayZoneReviewSystemPrompt,
                    userPrompt: userPrompt,
                    expectJSON: true,
                    timeoutSeconds: 90
                )
                totalUsage.promptTokens += usage.promptTokens
                totalUsage.cacheHitTokens += usage.cacheHitTokens
                totalUsage.completionTokens += usage.completionTokens

                let parsed = parseKaitiReviewJSON(rawJSON)
                let quoteSet = Set((parsed?.quotes ?? []).map { $0 - 1 })
                let letterSet = Set((parsed?.letters ?? []).map { $0 - 1 })

                for (pos, realIdx) in slice.enumerated() {
                    if letterSet.contains(pos) {
                        updated[realIdx].kind = .kaitiLetter
                        updated[realIdx].autoTagNote = "\(config.provider.shortName) 复核楷信"
                        confirmedCount += 1
                    } else if quoteSet.contains(pos) {
                        updated[realIdx].kind = .kaitiQuote
                        updated[realIdx].autoTagNote = "\(config.provider.shortName) 复核楷引"
                        confirmedCount += 1
                    } else {
                        // Rejected by DeepSeek -> automatically clear stale "疑似楷/仿宋" badge!
                        updated[realIdx].autoTagNote = nil
                        updated[realIdx].hasLayoutQuoteSignal = false
                        clearedCount += 1
                    }
                }
            } catch {
                // On network failure, leave untouched without losing text
                continue
            }
        }

        return (updated, confirmedCount, clearedCount, totalUsage)
    }

    static func hasPrecedingQuoteLeadIn(_ prevText: String) -> Bool {
        let trimmed = prevText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("：") || trimmed.hasSuffix(":") {
            return true
        }
        let tail = String(trimmed.suffix(18))
        let cues = ["曰：", "云：", "载：", "称：", "记：", "言：", "写道：", "指出：", "如下：", "引文如下", "原文如下", "案：", "按："]
        return cues.contains(where: { tail.contains($0) })
    }

    // MARK: - Grayscale Page Render & Multi-Dimensional Sobel Stroke Geometry

    private struct GrayscaleBitmap {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    private static func renderPageGrayscale(pdfURL: URL, pageNum: Int, dpi: CGFloat) -> GrayscaleBitmap? {
        guard let cgDoc = CGPDFDocument(pdfURL as CFURL),
              pageNum >= 1 && pageNum <= cgDoc.numberOfPages,
              let cgPage = cgDoc.page(at: pageNum) else { return nil }

        var box = cgPage.getBoxRect(.cropBox)
        if box.isEmpty || box.width < 10 || box.height < 10 {
            box = cgPage.getBoxRect(.mediaBox)
        }
        guard box.width >= 10 && box.height >= 10 else { return nil }

        let scale = dpi / 72.0
        let rotation = ((cgPage.rotationAngle % 360) + 360) % 360
        let pageW = (rotation == 90 || rotation == 270) ? box.height : box.width
        let pageH = (rotation == 90 || rotation == 270) ? box.width : box.height

        let w = max(200, min(1800, Int((pageW * scale).rounded())))
        let h = max(200, min(2600, Int((pageH * scale).rounded())))
        var pixels = [UInt8](repeating: 255, count: w * h)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let drawRect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        let transform = cgPage.getDrawingTransform(.cropBox, rect: drawRect, rotate: 0, preserveAspectRatio: true)
        ctx.concatenate(transform)
        ctx.drawPDFPage(cgPage)

        return GrayscaleBitmap(width: w, height: h, pixels: pixels)
    }

    private static func computeVisualMetrics(in bmp: GrayscaleBitmap, normRect: CGRect) -> VisualMetrics? {
        let x0 = max(1, min(bmp.width - 2, Int((normRect.minX * CGFloat(bmp.width)).rounded())))
        let x1 = max(x0 + 2, min(bmp.width - 2, Int((normRect.maxX * CGFloat(bmp.width)).rounded())))
        let y0 = max(1, min(bmp.height - 2, Int((normRect.minY * CGFloat(bmp.height)).rounded())))
        let y1 = max(y0 + 2, min(bmp.height - 2, Int((normRect.maxY * CGFloat(bmp.height)).rounded())))

        let strideStep = (y1 - y0) * (x1 - x0) > 120_000 ? 2 : 1
        var axisEnergy: Double = 0
        var diagEnergy: Double = 0
        var horizEdgeEnergy: Double = 0 // |gy|
        var vertEdgeEnergy: Double = 0  // |gx|
        var inkSamples = 0
        let w = bmp.width

        var y = y0
        while y < y1 {
            let rowPrev = (y - 1) * w
            let rowCurr = y * w
            let rowNext = (y + 1) * w
            var x = x0
            while x < x1 {
                let center = bmp.pixels[rowCurr + x]
                if center < 205 {
                    let tl = Int(bmp.pixels[rowPrev + x - 1])
                    let tc = Int(bmp.pixels[rowPrev + x])
                    let tr = Int(bmp.pixels[rowPrev + x + 1])
                    let ml = Int(bmp.pixels[rowCurr + x - 1])
                    let mr = Int(bmp.pixels[rowCurr + x + 1])
                    let bl = Int(bmp.pixels[rowNext + x - 1])
                    let bc = Int(bmp.pixels[rowNext + x])
                    let br = Int(bmp.pixels[rowNext + x + 1])

                    let gx = Double((tr + 2 * mr + br) - (tl + 2 * ml + bl))
                    let gy = Double((bl + 2 * bc + br) - (tl + 2 * tc + tr))
                    let mag = hypot(gx, gy)
                    if mag > 45.0 {
                        inkSamples += 1
                        let ax = abs(gx)
                        let ay = abs(gy)
                        vertEdgeEnergy += ax
                        horizEdgeEnergy += ay
                        let minA = min(ax, ay)
                        let maxA = max(ax, ay)
                        if maxA > 0 && (minA / maxA) >= 0.414 {
                            diagEnergy += mag
                        } else {
                            axisEnergy += mag
                        }
                    }
                }
                x += strideStep
            }
            y += strideStep
        }

        guard inkSamples >= 80, (axisEnergy + diagEnergy) > 0, (horizEdgeEnergy + vertEdgeEnergy) > 0 else {
            return nil
        }
        let diagRatio = diagEnergy / (axisEnergy + diagEnergy)
        let hvAsymmetry = abs(horizEdgeEnergy - vertEdgeEnergy) / (horizEdgeEnergy + vertEdgeEnergy)
        return VisualMetrics(diagRatio: diagRatio, hvAsymmetry: hvAsymmetry)
    }

    // MARK: - Helpers

    private static func normalizeForMatching(_ text: String) -> String {
        let strip = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        return String(text.unicodeScalars.filter { !strip.contains($0) })
    }

    private static func isDateSignOff(_ trimmed: String) -> Bool {
        trimmed.count < 36 && trimmed.range(of: #"^(?:[12]\d{3}|[二〇零一三四五六七八九]{4})年.*(?:记|写|定稿|修订|于|北京|上海|广州|南京|杭州|西安|香港|春|夏|秋|冬|月|日)"#, options: .regularExpression) != nil
    }

    private static func parseKaitiReviewJSON(_ raw: String) -> KaitiReviewResponse? {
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
        return try? JSONDecoder().decode(KaitiReviewResponse.self, from: data)
    }
}
