import Foundation

/// 扫描电子书杂乱信息检测与清洗引擎
/// 覆盖：数字图书馆水印/来源、页眉页脚残留、OCR黑边噪点与乱码、无意义符号串、多余空格
enum ClutterCleaner {

    enum ClutterCategory: String, CaseIterable, Identifiable {
        case watermark = "水印/来源"
        case pageNoise = "页码/页眉残留"
        case ocrGarbage = "OCR 乱码/噪点"
        case symbolLine = "无意义符号行"
        case repeatedShort = "高频重复短行"

        var id: String { rawValue }
    }

    struct DetectedClutterItem: Identifiable {
        let id: UUID = UUID()
        let chapterID: UUID
        let chapterTitle: String
        let blockID: UUID
        let sourcePage: Int
        let text: String
        let category: ClutterCategory
        let reason: String
        var isSelected: Bool = true
    }

    // MARK: - Watermark / Source Patterns

    private static let watermarkKeywords: [String] = [
        "超星", "读秀", "书生之家", "方正阿帕比", "Apabi", "SS号", "DXID", "SSID",
        "国家图书馆", "扫描版", "清晰扫描", "高清扫描", "仅供学习", "仅供试读",
        "请勿用于商业", "版权所有", "PDF制作", "电子书制作", "扫码关注", "微信公众号",
        "更多电子书", "免费下载", "盘搜", "网盘资源", "Z-Library", "Anna's Archive",
        "Library Genesis", "calibre", "Kindle伴侣", "苦瓜书盘"
    ]

    private static let urlOrEmailRegex = try? NSRegularExpression(
        pattern: #"(?:https?://\S+|www\.[a-zA-Z0-9\-\.]+\.[a-zA-Z]{2,}|[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,})"#,
        options: [.caseInsensitive]
    )

    private static let scanTimestampRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:(?:19|20)\d{2}[\-/年\.]\d{1,2}[\-/月\.]\d{1,2}(?:日)?(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?|\d{1,2}/\d{1,2}/\d{2,4}\s+\d{1,2}:\d{2}\s*(?:AM|PM)?)\s*$"#,
        options: [.caseInsensitive]
    )

    private static let galleyProofSlugRegex = try? NSRegularExpression(
        pattern: #"(?:\.indd\b|\.qxd\b|_int_\d+P|\b\d{13}_[A-Za-z0-9_]+\.indd|\b\d{1,2}/\d{1,2}/\d{2,4}\s+\d{1,2}:\d{2}\s*(?:AM|PM)\b)"#,
        options: [.caseInsensitive]
    )

    private static let printedTOCDotLeaderRegex = try? NSRegularExpression(
        pattern: #"^.{2,75}(?:\s*[\.·•…]{3,}\s*|\s+\.{1,2}\s*)(?:\d{1,4}|[ivxlcdm]{1,6})\s*$"#,
        options: [.caseInsensitive]
    )

    private static let ancientCenterFoldRegex = try? NSRegularExpression(
        pattern: #"^(?:卷[之第]?[一二三四五六七八九十百千万\d]{1,4}\s*(?:[一二三四五六七八九十百\d]{1,4}[页頁叶葉]?)?|[一二三四五六七八九十百\d]{1,4}[页頁叶葉]|四部丛刊|四庫全書|四库全书|景印文渊阁|影印文淵閣|续修四库全书)$"#
    )

    private static let standalonePageNumRegex = try? NSRegularExpression(
        pattern: #"^[\-\—\–·•\[\(\s•·]*(?:第\s*)?(?:\d{1,4}|[ivxlcdmIVXLCDM]{1,6}|[一二三四五六七八九十百零〇]{1,5})(?:\s*[页頁叶葉Pp\.])?[\-\—\–·•\]\)\s]*$"#
    )

    // MARK: - Import-Time Automatic Cleaning

    /// 导入阶段对单行/段落进行轻度安全清洗（去除异常连续空格与不可见控制字符）
    static func normalizeText(_ text: String) -> String {
        var s = text
        // Remove invisible control chars & zero-width spaces
        s = s.replacingOccurrences(of: #"[\u{200B}\u{200C}\u{200D}\u{FEFF}\u{00AD}]"#, with: "", options: .regularExpression)
        // Collapse 3+ spaces inside CJK text
        s = s.replacingOccurrences(of: #"(?<=[\u{4E00}-\u{9FFF}])[ \t]+(?=[\u{4E00}-\u{9FFF}])"#, with: "", options: .regularExpression)
        // Collapse multiple spaces into single space
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isGalleyProofSlug(_ text: String) -> Bool {
        guard let rx = galleyProofSlugRegex else { return false }
        return rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isPrintedTOCDotLeader(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 6 && t.count <= 110, let rx = printedTOCDotLeaderRegex else { return false }
        return rx.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    static func isAncientCenterFoldNoise(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && t.count <= 16, let rx = ancientCenterFoldRegex else { return false }
        return rx.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// 判断一行是否在导入阶段就应直接丢弃（高置信度扫描水印/校样页脚/纯符号黑边噪点）
    static func shouldDropLineOnImport(_ rawText: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        if text.count <= 90 && matchesWatermark(text) != nil {
            return true
        }
        if text.count <= 120 && isGalleyProofSlug(text) {
            return true
        }
        if isPureSymbolOrEdgeNoise(text) {
            return true
        }
        if matchesScanTimestamp(text) {
            return true
        }
        return false
    }

    // MARK: - Workbench Interactive Clutter Scan

    /// 扫描整本书籍（或指定章节）中的疑似杂乱块，供用户在清理面板中预览勾选后一键删除
    static func scanProject(_ project: BookProject, onlyChapterID: UUID? = nil) -> [DetectedClutterItem] {
        var items: [DetectedClutterItem] = []

        // First count short-line frequencies across the whole book to catch missed running headers/watermarks
        var shortLineFreq: [String: Int] = [:]
        for ch in project.chapters {
            for b in ch.blocks where b.kind == .paragraph || b.kind == .caption {
                let t = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count >= 2 && t.count <= 32 {
                    let norm = normalizeForFrequency(t)
                    if !norm.isEmpty {
                        shortLineFreq[norm, default: 0] += 1
                    }
                }
            }
        }

        let targetChapters = onlyChapterID == nil
            ? project.chapters
            : project.chapters.filter { $0.id == onlyChapterID }

        for chapter in targetChapters {
            for block in chapter.blocks {
                guard block.kind != .image && block.kind != .table && block.kind != .divider else { continue }
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: "(空段落)", category: .symbolLine, reason: "空白段落"
                    ))
                    continue
                }

                // 1. Watermarks / download source / URLs
                if let wmReason = matchesWatermark(text), text.count <= 140 {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: text, category: .watermark, reason: wmReason
                    ))
                    continue
                }

                // 2. Scan timestamps
                if matchesScanTimestamp(text) {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: text, category: .watermark, reason: "扫描时间戳"
                    ))
                    continue
                }

                // 3. Standalone page numbers
                if text.count <= 16 && matchesStandalonePageNum(text) && block.kind == .paragraph {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: text, category: .pageNoise, reason: "残留独立页码"
                    ))
                    continue
                }

                // 4. Pure symbols / black-border noise
                if isPureSymbolOrEdgeNoise(text) {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: text, category: .symbolLine, reason: "扫描黑边/无意义符号"
                    ))
                    continue
                }

                // 5. OCR garbage fragments (isolated 1-2 strange chars or high non-word ratio)
                if let ocrReason = detectOCRGarbage(text, isFromOCR: block.isFromOCR) {
                    items.append(DetectedClutterItem(
                        chapterID: chapter.id, chapterTitle: chapter.title,
                        blockID: block.id, sourcePage: block.sourcePage,
                        text: text, category: .ocrGarbage, reason: ocrReason
                    ))
                    continue
                }

                // 6. Repeated short lines (likely missed running headers/footers)
                if text.count >= 2 && text.count <= 32 && block.kind == .paragraph {
                    let norm = normalizeForFrequency(text)
                    if let freq = shortLineFreq[norm], freq >= 3 {
                        items.append(DetectedClutterItem(
                            chapterID: chapter.id, chapterTitle: chapter.title,
                            blockID: block.id, sourcePage: block.sourcePage,
                            text: text, category: .repeatedShort, reason: "全书重复出现 \(freq) 次（疑似页眉/页脚）"
                        ))
                        continue
                    }
                }
            }
        }

        return items
    }

    // MARK: - Detection Rules

    private static func matchesWatermark(_ text: String) -> String? {
        let lower = text.lowercased()
        for kw in watermarkKeywords {
            if lower.contains(kw.lowercased()) {
                return "包含来源/水印词「\(kw)」"
            }
        }
        if let regex = urlOrEmailRegex {
            let range = NSRange(text.startIndex..., in: text)
            if regex.firstMatch(in: text, range: range) != nil {
                return "包含网址或邮箱"
            }
        }
        return nil
    }

    private static func matchesScanTimestamp(_ text: String) -> Bool {
        guard let regex = scanTimestampRegex else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func matchesStandalonePageNum(_ text: String) -> Bool {
        guard let regex = standalonePageNumRegex else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isPureSymbolOrEdgeNoise(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return true }
        var meaningful = 0
        var symbols = 0
        for scalar in stripped.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if isMeaningfulScalar(scalar) {
                meaningful += 1
            } else {
                symbols += 1
            }
        }
        if meaningful == 0 && symbols > 0 { return true }
        if stripped.count <= 12 && symbols >= 3 && Double(symbols) / Double(meaningful + symbols) > 0.65 {
            return true
        }
        return false
    }

    private static func detectOCRGarbage(_ text: String, isFromOCR: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Isolated single stray character from scan margin
        if trimmed.count == 1 && isFromOCR {
            return "孤立单字（疑似扫描边缘噪点）"
        }

        // High proportion of replacement / garbled / non-standard symbols
        var garbled = 0
        var total = 0
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            total += 1
            if scalar.value == 0xFFFD || (scalar.value >= 0xE000 && scalar.value <= 0xF8FF) {
                garbled += 1
            } else if "|\\~^`_=§¤¦¨¬¯´¸".unicodeScalars.contains(scalar) {
                garbled += 1
            }
        }
        if total > 0 && garbled >= 2 && Double(garbled) / Double(total) >= 0.30 {
            return "含大量 OCR 乱码/异常符号"
        }
        return nil
    }

    private static func isMeaningfulScalar(_ s: UnicodeScalar) -> Bool {
        if (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value) {
            return true
        }
        return CharacterSet.alphanumerics.contains(s)
    }

    private static func normalizeForFrequency(_ text: String) -> String {
        text.replacingOccurrences(of: #"[0-9一二三四五六七八九十·•\-—–\s]+"#, with: "", options: .regularExpression)
            .lowercased()
    }
}
