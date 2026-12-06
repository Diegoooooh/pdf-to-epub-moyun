import Foundation
import AppKit
import PDFKit
import Vision
import CoreGraphics

/// 混合式 PDF 智能解析引擎：
/// - 文字页：使用 PDFKit 提取文字、字体名、字号、缩进与几何坐标
/// - 扫描页：自动切换 Apple Vision 本地离线高精度 OCR（支持简/繁/英及竖排）
/// - 版面重建：双栏排序、去页眉页脚页码、跨行/跨页断句重连、楷体引文与信件自动识别、脚注分离、书签/正则自动分章
final class PDFExtractionEngine {

    struct ExtractedLine {
        let text: String
        let pageIndex: Int // 1-based
        let normX: CGFloat // 0...1 left-to-right
        let normY: CGFloat // 0...1 top-to-bottom (0 is top edge)
        let normWidth: CGFloat
        let normHeight: CGFloat
        let fontSize: CGFloat
        let isBold: Bool
        let isKaitiOrFangsong: Bool
        let isFromOCR: Bool
        let isVertical: Bool
    }

    struct OutlineEntry {
        let title: String
        let level: Int
        let pageIndex: Int // 1-based
    }

    enum ExtractionError: LocalizedError {
        case cannotOpenPDF
        case emptyPDF

        var errorDescription: String? {
            switch self {
            case .cannotOpenPDF: return "无法打开该 PDF 文件，请确认文件未损坏且未加密。"
            case .emptyPDF: return "该 PDF 文件不包含任何页面。"
            }
        }
    }

    // MARK: - Main Entry Point

    static func extractProject(
        from url: URL,
        settings: TypesettingSettings,
        enableFootnotes: Bool = true,
        progressHandler: @escaping (ExtractionProgress) -> Void
    ) throws -> BookProject {
        guard let document = PDFDocument(url: url) else {
            throw ExtractionError.cannotOpenPDF
        }
        let pageCount = document.pageCount
        guard pageCount > 0 else {
            throw ExtractionError.emptyPDF
        }

        var project = BookProject()
        project.sourcePDFPath = url.path
        project.totalPages = pageCount
        project.settings = settings

        // Metadata from PDF attributes (with scanning-software placeholder blacklist & clean filename fallback)
        let attrs = document.documentAttributes ?? [:]
        let filenameMeta = TextFidelityEngine.cleanFilenameForBookTitle(url.deletingPathExtension().lastPathComponent)
        let validPDFTitle = TextFidelityEngine.sanitizePDFMetadataValue(attrs[PDFDocumentAttribute.titleAttribute] as? String)
        let validPDFAuthor = TextFidelityEngine.sanitizePDFMetadataValue(attrs[PDFDocumentAttribute.authorAttribute] as? String)
        project.title = validPDFTitle ?? filenameMeta.title
        project.author = validPDFAuthor ?? filenameMeta.author ?? "佚名"

        // Extract Page 1 as default cover image
        if let firstPage = document.page(at: 0) {
            project.coverImageData = renderPageJPEG(page: firstPage, maxWidth: 900, quality: 0.85)
        }

        // Extract PDF Outline (bookmarks)
        var outlineEntries: [OutlineEntry] = []
        if let root = document.outlineRoot {
            collectOutline(node: root, level: 0, document: document, into: &outlineEntries)
        }

        var allLines: [ExtractedLine] = []
        var pageImages: [Int: [Data]] = [:]
        var textPages = 0
        var ocrPages = 0

        for idx in 0..<pageCount {
            autoreleasepool {
                let pageNum = idx + 1
                guard let page = document.page(at: idx) else { return }

                progressHandler(ExtractionProgress(
                    currentPage: pageNum,
                    totalPages: pageCount,
                    stageDescription: "正在分析第 \(pageNum) / \(pageCount) 页...",
                    ocrPagesProcessed: ocrPages
                ))

                let hasUsableText = !settings.forceOCR && pageHasUsableTextLayer(page)
                var currentPageLines: [ExtractedLine] = []
                if hasUsableText {
                    textPages += 1
                    currentPageLines = extractTextLayerLines(page: page, pageNum: pageNum, detectTwoColumn: settings.detectTwoColumn)
                    allLines.append(contentsOf: currentPageLines)
                } else {
                    ocrPages += 1
                    progressHandler(ExtractionProgress(
                        currentPage: pageNum,
                        totalPages: pageCount,
                        stageDescription: "第 \(pageNum) / \(pageCount) 页为扫描件，正在执行离线 OCR...",
                        ocrPagesProcessed: ocrPages
                    ))
                    currentPageLines = extractOCRLines(page: page, pageNum: pageNum, detectTwoColumn: settings.detectTwoColumn)
                    allLines.append(contentsOf: currentPageLines)
                }

                // Extract figures from full-page plates, mixed XObjects, and scanned illustration bands
                if settings.extractImages && pageNum > 1 {
                    let figures = detectAndExtractFigures(page: page, lines: currentPageLines, isOCRPage: !hasUsableText, settings: settings)
                    if !figures.isEmpty {
                        pageImages[pageNum, default: []].append(contentsOf: figures)
                    }
                }
            }
        }

        project.textPageCount = textPages
        project.ocrPageCount = ocrPages

        progressHandler(ExtractionProgress(
            currentPage: pageCount,
            totalPages: pageCount,
            stageDescription: "正在清洗页眉页脚、重连断句并构建多级目录...",
            ocrPagesProcessed: ocrPages
        ))

        // 1. Strip running headers, footers, page numbers & obvious scan watermarks/noise
        let headerCleaned = settings.removeHeadersFooters ? stripHeadersFootersAndPageNumbers(allLines, totalPages: pageCount) : allLines
        let cleanedLines = headerCleaned.compactMap { line -> ExtractedLine? in
            let normalized = ClutterCleaner.normalizeText(line.text)
            if settings.removeHeadersFooters && ClutterCleaner.shouldDropLineOnImport(normalized) {
                return nil
            }
            return ExtractedLine(
                text: normalized,
                pageIndex: line.pageIndex,
                normX: line.normX,
                normY: line.normY,
                normWidth: line.normWidth,
                normHeight: line.normHeight,
                fontSize: line.fontSize,
                isBold: line.isBold,
                isKaitiOrFangsong: line.isKaitiOrFangsong,
                isFromOCR: line.isFromOCR,
                isVertical: line.isVertical
            )
        }

        // 2. Extract publisher / ISBN / author strictly from copyright pages (first 8 & last 4 pages)
        let linesByPage = Dictionary(grouping: allLines, by: \.pageIndex)
        let pageTextPairs = linesByPage.keys.sorted().map { p in
            (pageNum: p, text: (linesByPage[p] ?? []).map(\.text).joined(separator: "\n"))
        }
        let copyrightMeta = TextFidelityEngine.extractMetadataFromCopyrightPages(pageTexts: pageTextPairs)
        if let pub = copyrightMeta.publisher, !pub.isEmpty { project.publisher = pub }
        if let isbn = copyrightMeta.isbn, !isbn.isEmpty { project.isbn = isbn }
        if validPDFTitle == nil, let cpTitle = TextFidelityEngine.sanitizePDFMetadataValue(copyrightMeta.title) {
            project.title = cpTitle
        }
        if (project.author == "佚名" || validPDFAuthor == nil),
           let auth = TextFidelityEngine.sanitizePDFMetadataValue(copyrightMeta.author) {
            project.author = auth
        }

        // 3. Compute dominant body font size, left margin, and right edge (boundingBox-driven paragraphing)
        let bodyFontSize = estimateDominantFontSize(cleanedLines)
        let bodyLeftMargin = estimateDominantLeftMargin(cleanedLines)
        let bodyRightEdge = estimateDominantRightEdge(cleanedLines)

        // 4. Separate bottom-of-page footnotes vs main body lines per page
        let (bodyLines, extractedFootnotesByPage) = separateFootnotes(from: cleanedLines, bodyFontSize: bodyFontSize)

        // 5. Reconstruct paragraphs, headings, tables, kaiti quotes/letters, and deferred figures
        var blocks = buildContentBlocks(
            from: bodyLines,
            pageImages: pageImages,
            bodyFontSize: bodyFontSize,
            bodyLeftMargin: bodyLeftMargin,
            bodyRightEdge: bodyRightEdge,
            settings: settings
        )
        blocks = TextFidelityEngine.normalizeEnglishBookBlocks(blocks).blocks

        // 6. 按开关决定是否保留并重排脚注（关闭则彻底删去正文注码与页底注释）
        let allFootnotes: [FootnoteItem]
        if enableFootnotes {
            allFootnotes = extractedFootnotesByPage.keys.sorted().flatMap { extractedFootnotesByPage[$0] ?? [] }
        } else {
            blocks = FootnoteEngine.stripAllFootnotes(from: blocks)
            allFootnotes = []
        }
        let singleChapterTitle = project.title.isEmpty ? "全文正文" : project.title
        let rawChapters: [BookChapter]
        if enableFootnotes {
            rawChapters = FootnoteEngine.renumberAllChapters([
                BookChapter(
                    title: singleChapterTitle,
                    level: 1,
                    blocks: blocks,
                    footnotes: allFootnotes
                )
            ])
        } else {
            rawChapters = [
                BookChapter(
                    title: singleChapterTitle,
                    level: 1,
                    blocks: blocks,
                    footnotes: []
                )
            ]
        }
        let post = TextFidelityEngine.postProcessChapters(rawChapters)
        project.chapters = post.chapters
        project.qualityIssues = post.issues

        // Auto-detect language
        let sampleText = blocks.prefix(20).map(\.text).joined(separator: " ")
        project.language = detectLanguage(sampleText)

        return project
    }

    // MARK: - Streaming Chunk Extraction (For Sync AI-Assisted Offline OCR)

    static func extractDocumentHeader(from url: URL, settings: TypesettingSettings) throws -> (document: PDFDocument, project: BookProject) {
        guard let document = PDFDocument(url: url) else { throw ExtractionError.cannotOpenPDF }
        guard document.pageCount > 0 else { throw ExtractionError.emptyPDF }
        var project = BookProject()
        project.sourcePDFPath = url.path
        project.totalPages = document.pageCount
        project.settings = settings
        let attrs = document.documentAttributes ?? [:]
        let filenameMeta = TextFidelityEngine.cleanFilenameForBookTitle(url.deletingPathExtension().lastPathComponent)
        let validPDFTitle = TextFidelityEngine.sanitizePDFMetadataValue(attrs[PDFDocumentAttribute.titleAttribute] as? String)
        let validPDFAuthor = TextFidelityEngine.sanitizePDFMetadataValue(attrs[PDFDocumentAttribute.authorAttribute] as? String)
        project.title = validPDFTitle ?? filenameMeta.title
        project.author = validPDFAuthor ?? filenameMeta.author ?? "佚名"
        if let firstPage = document.page(at: 0) {
            project.coverImageData = renderPageJPEG(page: firstPage, maxWidth: 900, quality: 0.85)
        }
        return (document, project)
    }

    static func extractPageChunk(
        document: PDFDocument,
        startIdx: Int,
        endIdx: Int,
        settings: TypesettingSettings,
        onPageProgress: ((Int, Bool) -> Void)? = nil
    ) -> (blocks: [ContentBlock], footnotes: [FootnoteItem], textPages: Int, ocrPages: Int) {
        let totalPages = document.pageCount
        var allLines: [ExtractedLine] = []
        var pageImages: [Int: [Data]] = [:]
        var textPages = 0
        var ocrPages = 0

        for idx in startIdx..<min(endIdx, totalPages) {
            autoreleasepool {
                let pageNum = idx + 1
                guard let page = document.page(at: idx) else { return }
                let hasUsableText = !settings.forceOCR && pageHasUsableTextLayer(page)
                var currentPageLines: [ExtractedLine] = []
                if hasUsableText {
                    textPages += 1
                    onPageProgress?(pageNum, false)
                    currentPageLines = extractTextLayerLines(page: page, pageNum: pageNum, detectTwoColumn: settings.detectTwoColumn)
                } else {
                    ocrPages += 1
                    onPageProgress?(pageNum, true)
                    currentPageLines = extractOCRLines(page: page, pageNum: pageNum, detectTwoColumn: settings.detectTwoColumn)
                }
                allLines.append(contentsOf: currentPageLines)
                if settings.extractImages && pageNum > 1 {
                    let figures = detectAndExtractFigures(page: page, lines: currentPageLines, isOCRPage: !hasUsableText, settings: settings)
                    if !figures.isEmpty {
                        pageImages[pageNum, default: []].append(contentsOf: figures)
                    }
                }
            }
        }

        let headerCleaned = settings.removeHeadersFooters ? stripHeadersFootersAndPageNumbers(allLines, totalPages: max(2, endIdx - startIdx)) : allLines
        let cleanedLines = headerCleaned.compactMap { line -> ExtractedLine? in
            let normalized = ClutterCleaner.normalizeText(line.text)
            if settings.removeHeadersFooters && ClutterCleaner.shouldDropLineOnImport(normalized) { return nil }
            return ExtractedLine(
                text: normalized, pageIndex: line.pageIndex, normX: line.normX, normY: line.normY,
                normWidth: line.normWidth, normHeight: line.normHeight, fontSize: line.fontSize,
                isBold: line.isBold, isKaitiOrFangsong: line.isKaitiOrFangsong, isFromOCR: line.isFromOCR, isVertical: line.isVertical
            )
        }
        let bodyFontSize = estimateDominantFontSize(cleanedLines)
        let bodyLeftMargin = estimateDominantLeftMargin(cleanedLines)
        let bodyRightEdge = estimateDominantRightEdge(cleanedLines)
        let (bodyLines, fnByPage) = separateFootnotes(from: cleanedLines, bodyFontSize: bodyFontSize)
        let blocks = buildContentBlocks(from: bodyLines, pageImages: pageImages, bodyFontSize: bodyFontSize, bodyLeftMargin: bodyLeftMargin, bodyRightEdge: bodyRightEdge, settings: settings)
        let fns = fnByPage.keys.sorted().flatMap { fnByPage[$0] ?? [] }
        return (blocks, fns, textPages, ocrPages)
    }

    // MARK: - Direct AI Vision Page Preparation

    struct VisionPagePayload {
        let pageNum: Int
        let hasTextLayer: Bool
        let textBlocks: [ContentBlock]
        let footnotes: [FootnoteItem]
        let pageJPEG: Data?
        let figures: [Data]
    }

    static func prepareVisionPage(document: PDFDocument, idx: Int, settings: TypesettingSettings) -> VisionPagePayload {
        let pageNum = idx + 1
        guard let page = document.page(at: idx) else {
            return VisionPagePayload(pageNum: pageNum, hasTextLayer: false, textBlocks: [], footnotes: [], pageJPEG: nil, figures: [])
        }
        return autoreleasepool {
            let hasUsableText = !settings.forceOCR && pageHasUsableTextLayer(page)
            if hasUsableText {
                let lines = extractTextLayerLines(page: page, pageNum: pageNum, detectTwoColumn: settings.detectTwoColumn)
                let cleaned = lines.compactMap { l -> ExtractedLine? in
                    let n = ClutterCleaner.normalizeText(l.text)
                    if settings.removeHeadersFooters && ClutterCleaner.shouldDropLineOnImport(n) { return nil }
                    return ExtractedLine(text: n, pageIndex: l.pageIndex, normX: l.normX, normY: l.normY, normWidth: l.normWidth, normHeight: l.normHeight, fontSize: l.fontSize, isBold: l.isBold, isKaitiOrFangsong: l.isKaitiOrFangsong, isFromOCR: false, isVertical: l.isVertical)
                }
                let bodyFontSize = estimateDominantFontSize(cleaned)
                let bodyLeftMargin = estimateDominantLeftMargin(cleaned)
                let bodyRightEdge = estimateDominantRightEdge(cleaned)
                let (bodyLines, fnByPage) = separateFootnotes(from: cleaned, bodyFontSize: bodyFontSize)
                let figs = (settings.extractImages && pageNum > 1) ? detectAndExtractFigures(page: page, lines: lines, isOCRPage: false, settings: settings) : []
                var imgMap: [Int: [Data]] = [:]
                if !figs.isEmpty { imgMap[pageNum] = figs }
                let blocks = buildContentBlocks(from: bodyLines, pageImages: imgMap, bodyFontSize: bodyFontSize, bodyLeftMargin: bodyLeftMargin, bodyRightEdge: bodyRightEdge, settings: settings)
                return VisionPagePayload(pageNum: pageNum, hasTextLayer: true, textBlocks: blocks, footnotes: fnByPage[pageNum] ?? [], pageJPEG: nil, figures: figs)
            } else {
                let jpeg = renderPageJPEG(page: page, maxWidth: 1400, quality: 0.82)
                let figs: [Data]
                if settings.extractImages && pageNum > 1 {
                    figs = extractEmbeddedXObjectImages(from: page, maxWidth: settings.compressImagesForSendToKindle ? settings.maxImageWidth : 1800, quality: 0.82, skipFullPageScans: true)
                } else {
                    figs = []
                }
                return VisionPagePayload(pageNum: pageNum, hasTextLayer: false, textBlocks: [], footnotes: [], pageJPEG: jpeg, figures: figs)
            }
        }
    }

    // MARK: - Text Layer Check

    private static func pageHasUsableTextLayer(_ page: PDFPage) -> Bool {
        guard let raw = page.string else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 25 { return false }

        // Check for garbled Private Use Area / replacement chars common in bad OCR PDFs
        let scalars = trimmed.unicodeScalars
        var badCount = 0
        var validCount = 0
        for s in scalars {
            if s.value == 0xFFFD || (s.value >= 0xE000 && s.value <= 0xF8FF) {
                badCount += 1
            } else if !CharacterSet.whitespacesAndNewlines.contains(s) {
                validCount += 1
            }
        }
        guard validCount >= 18 else { return false }
        let badRatio = Double(badCount) / Double(validCount + badCount)
        return badRatio < 0.25
    }

    // MARK: - Text Layer Extraction (PDFKit + Attributed Font Inspection)

    private static func extractTextLayerLines(page: PDFPage, pageNum: Int, detectTwoColumn: Bool) -> [ExtractedLine] {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return [] }

        guard let fullSelection = page.selection(for: bounds) else {
            return fallbackStringLines(page: page, pageNum: pageNum)
        }

        let lineSelections = fullSelection.selectionsByLine()
        if lineSelections.isEmpty {
            return fallbackStringLines(page: page, pageNum: pageNum)
        }

        var lines: [ExtractedLine] = []
        for sel in lineSelections {
            let rawText = (sel.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }

            let rect = sel.bounds(for: page)
            let normX = max(0, min(1, (rect.minX - bounds.minX) / bounds.width))
            // PDF Y is bottom-up; convert to top-down (0 = top, 1 = bottom)
            let normY = max(0, min(1, 1.0 - ((rect.maxY - bounds.minY) / bounds.height)))
            let normW = max(0, min(1, rect.width / bounds.width))
            let normH = max(0, min(1, rect.height / bounds.height))

            var fontSize: CGFloat = max(8, rect.height * 0.82)
            var isBold = false
            var isKaiti = false

            if let attr = sel.attributedString, attr.length > 0 {
                let fontInfo = inspectDominantFont(in: attr)
                if fontInfo.size > 0 { fontSize = fontInfo.size }
                isBold = fontInfo.isBold
                isKaiti = fontInfo.isKaitiOrFangsong
            }

            let isVertical = normH > normW * 2.2 && rawText.count >= 3

            lines.append(ExtractedLine(
                text: rawText,
                pageIndex: pageNum,
                normX: normX,
                normY: normY,
                normWidth: normW,
                normHeight: normH,
                fontSize: fontSize,
                isBold: isBold,
                isKaitiOrFangsong: isKaiti,
                isFromOCR: false,
                isVertical: isVertical
            ))
        }

        return sortLinesInReadingOrder(lines, detectTwoColumn: detectTwoColumn)
    }

    private static func fallbackStringLines(page: PDFPage, pageNum: Int) -> [ExtractedLine] {
        guard let text = page.string else { return [] }
        let rawLines = text.components(separatedBy: .newlines)
        var result: [ExtractedLine] = []
        let total = max(1, rawLines.count)
        for (i, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            result.append(ExtractedLine(
                text: trimmed,
                pageIndex: pageNum,
                normX: 0.12,
                normY: CGFloat(i) / CGFloat(total),
                normWidth: 0.76,
                normHeight: 0.02,
                fontSize: 11,
                isBold: false,
                isKaitiOrFangsong: false,
                isFromOCR: false,
                isVertical: false
            ))
        }
        return result
    }

    private static func inspectDominantFont(in attr: NSAttributedString) -> (size: CGFloat, isBold: Bool, isKaitiOrFangsong: Bool) {
        var sizeWeights: [CGFloat: Int] = [:]
        var boldChars = 0
        var kaitiChars = 0
        var totalChars = 0

        let fullRange = NSRange(location: 0, length: attr.length)
        attr.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let count = range.length
            totalChars += count
            let roundedSize = (font.pointSize * 2).rounded() / 2
            sizeWeights[roundedSize, default: 0] += count

            let name = (font.fontName + " " + (font.familyName ?? "")).lowercased()
            let traits = font.fontDescriptor.symbolicTraits
            if traits.contains(.bold) || name.contains("bold") || name.contains("hei") || name.contains("semibold") || name.contains("heavy") {
                boldChars += count
            }
            if name.contains("kai") || name.contains("fangsong") || name.contains("fang") || name.contains("楷") || name.contains("仿宋") || name.contains("biaukai") || name.contains("dfkai") || traits.contains(.italic) {
                kaitiChars += count
            }
        }

        let dominantSize = sizeWeights.max(by: { $0.value < $1.value })?.key ?? 11
        let isBold = totalChars > 0 && Double(boldChars) / Double(totalChars) > 0.6
        let isKaiti = totalChars > 0 && Double(kaitiChars) / Double(totalChars) > 0.55
        return (dominantSize, isBold, isKaiti)
    }

    // MARK: - Apple Vision Offline OCR

    private static func extractOCRLines(page: PDFPage, pageNum: Int, detectTwoColumn: Bool) -> [ExtractedLine] {
        guard let cgImage = renderPageCGImage(page: page, scale: 2.5) else { return [] }

        var recognized: [ExtractedLine] = []
        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                let box = obs.boundingBox
                // Vision boundingBox is normalized bottom-left origin; convert to top-down
                let normX = box.minX
                let normY = max(0, min(1, 1.0 - box.maxY))
                let normW = box.width
                let normH = box.height
                let isVertical = normH > normW * 2.2 && text.count >= 3
                let approxFontSize: CGFloat = isVertical ? max(9, normW * 600) : max(9, normH * 780)

                recognized.append(ExtractedLine(
                    text: text,
                    pageIndex: pageNum,
                    normX: normX,
                    normY: normY,
                    normWidth: normW,
                    normHeight: normH,
                    fontSize: approxFontSize,
                    isBold: false,
                    isKaitiOrFangsong: false,
                    isFromOCR: true,
                    isVertical: isVertical
                ))
            }
        }

        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])

        return sortLinesInReadingOrder(recognized, detectTwoColumn: detectTwoColumn)
    }

    // MARK: - Reading Order (Vertical RTL + Ancient Center-Fold & Double-Row Annotation + Two-Column)

    static func sortLinesInReadingOrder(_ lines: [ExtractedLine], detectTwoColumn: Bool) -> [ExtractedLine] {
        guard lines.count > 1 else { return lines }

        // Check if page is predominantly vertical Chinese text (影印古籍 / 竖版专著 -> 自动转现代横排)
        let verticalCount = lines.filter(\.isVertical).count
        if Double(verticalCount) / Double(lines.count) > 0.50 {
            return processVerticalAncientLines(lines)
        }

        // Check if page is two-column horizontal layout
        if detectTwoColumn && isTwoColumnPage(lines) {
            let leftCol = lines.filter { ($0.normX + $0.normWidth * 0.5) < 0.50 }
                .sorted { ($0.normY, $0.normX) < ($1.normY, $1.normX) }
            let rightCol = lines.filter { ($0.normX + $0.normWidth * 0.5) >= 0.50 }
                .sorted { ($0.normY, $0.normX) < ($1.normY, $1.normX) }
            return leftCol + rightCol
        }

        // Standard horizontal: group lines on nearly the same Y, then left-to-right
        return lines.sorted { a, b in
            if abs(a.normY - b.normY) < 0.012 {
                return a.normX < b.normX
            }
            return a.normY < b.normY
        }
    }

    /// 影印本古籍与竖版专著专用版面重组：
    /// 1) 自动剔除版心/中缝/鱼尾（如页中 `0.45..0.55` 处的书名卷次叶码或 `ClutterCleaner.isAncientCenterFoldNoise`）
    /// 2) 严格按传统「自右向左、自上而下」列序重排
    /// 3) 自动识别并整合「双行小字夹注」（列宽明显窄于正文列宽 `< 0.68x` 的相邻双行小字合并为行内 `（…）`）
    static func processVerticalAncientLines(_ lines: [ExtractedLine]) -> [ExtractedLine] {
        let widths = lines.map(\.normWidth).filter { $0 > 0.005 }.sorted()
        let medianW = widths.isEmpty ? 0.04 : widths[widths.count / 2]

        // 1. Strip center-fold (版心/中缝/鱼尾) & outer woodblock margin noise
        let filtered = lines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if ClutterCleaner.isAncientCenterFoldNoise(t) { return false }
            let centerX = line.normX + line.normWidth * 0.5
            let inCenterFoldBand = centerX > 0.44 && centerX < 0.56 && t.count <= 16
            if inCenterFoldBand && (
                t.range(of: #"^[一二三四五六七八九十百千万卷第叶頁页\d\s·•]+$"#, options: .regularExpression) != nil
                || t.range(of: #"(?:卷[一二三四五六七八九十百千万\d]+|第?[一二三四五六七八九十百千万\d]+[叶頁页])$"#, options: .regularExpression) != nil
            ) {
                return false
            }
            return true
        }

        // 2. Right-to-left columns, top-to-bottom within each column
        let colTol = max(0.022, medianW * 0.55)
        let sorted = filtered.sorted { a, b in
            let ax = a.normX + a.normWidth * 0.5
            let bx = b.normX + b.normWidth * 0.5
            if abs(ax - bx) > colTol {
                return ax > bx // Right column first!
            }
            return a.normY < b.normY
        }

        // 3. Merge adjacent narrow double-row inline annotations (双行小字夹注 -> （…）)
        var merged: [ExtractedLine] = []
        var i = 0
        while i < sorted.count {
            let cur = sorted[i]
            if cur.normWidth < medianW * 0.68 && cur.text.count >= 2 {
                var noteText = cur.text
                var j = i + 1
                while j < sorted.count {
                    let nxt = sorted[j]
                    let sameBandX = abs((nxt.normX + nxt.normWidth * 0.5) - (cur.normX + cur.normWidth * 0.5)) < medianW * 1.15
                    if nxt.normWidth < medianW * 0.68 && sameBandX {
                        noteText += nxt.text
                        j += 1
                    } else {
                        break
                    }
                }
                merged.append(ExtractedLine(
                    text: "（\(noteText)）",
                    pageIndex: cur.pageIndex,
                    normX: cur.normX,
                    normY: cur.normY,
                    normWidth: cur.normWidth,
                    normHeight: cur.normHeight,
                    fontSize: cur.fontSize,
                    isBold: cur.isBold,
                    isKaitiOrFangsong: cur.isKaitiOrFangsong,
                    isFromOCR: cur.isFromOCR,
                    isVertical: cur.isVertical
                ))
                i = j
            } else {
                merged.append(cur)
                i += 1
            }
        }
        return merged
    }

    private static func isTwoColumnPage(_ lines: [ExtractedLine]) -> Bool {
        let bodyLines = lines.filter { $0.normY > 0.10 && $0.normY < 0.90 }
        guard bodyLines.count >= 12 else { return false }

        let leftOnly = bodyLines.filter { $0.normX + $0.normWidth < 0.51 }
        let rightOnly = bodyLines.filter { $0.normX > 0.49 }
        let spanning = bodyLines.filter { $0.normX < 0.42 && ($0.normX + $0.normWidth) > 0.58 }

        return leftOnly.count >= 5 && rightOnly.count >= 5 && Double(spanning.count) / Double(bodyLines.count) < 0.18
    }

    // MARK: - Header / Footer / Page Number Stripping

    private static func stripHeadersFootersAndPageNumbers(_ lines: [ExtractedLine], totalPages: Int) -> [ExtractedLine] {
        // Count repeating normalized texts in top/bottom bands
        var topBandCounts: [String: Int] = [:]
        var bottomBandCounts: [String: Int] = [:]

        for line in lines {
            let normalized = normalizeForHeaderCheck(line.text)
            guard !normalized.isEmpty else { continue }
            if line.normY < 0.09 {
                topBandCounts[normalized, default: 0] += 1
            } else if line.normY > 0.90 {
                bottomBandCounts[normalized, default: 0] += 1
            }
        }

        let repeatThreshold = max(2, min(4, totalPages / 4))

        return lines.filter { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.normY < 0.095 || line.normY > 0.905 {
                if isStandalonePageNumber(text) { return false }
                let norm = normalizeForHeaderCheck(text)
                if line.normY < 0.095 && (topBandCounts[norm] ?? 0) >= repeatThreshold {
                    return false
                }
                if line.normY > 0.905 && (bottomBandCounts[norm] ?? 0) >= repeatThreshold {
                    return false
                }
            }
            return true
        }
    }

    private static func normalizeForHeaderCheck(_ text: String) -> String {
        // Remove digits & punctuation so "第一章 3" and "第一章 5" match as the same running header
        let cleaned = text.replacingOccurrences(of: #"[0-9一二三四五六七八九十·•\-—–\s]+"#, with: "", options: .regularExpression)
        return cleaned.lowercased()
    }

    private static func isStandalonePageNumber(_ text: String) -> Bool {
        let pattern = #"^[\-\—\–·•\[\(\s]*(?:第\s*)?(?:\d+|[ivxlcdmIVXLCDM]+)(?:\s*页)?[\-\—\–·•\]\)\s]*$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: - Footnote Separation

    private static func separateFootnotes(
        from lines: [ExtractedLine],
        bodyFontSize: CGFloat
    ) -> (body: [ExtractedLine], footnotesByPage: [Int: [FootnoteItem]]) {
        var body: [ExtractedLine] = []
        var footnotesByPage: [Int: [FootnoteItem]] = [:]

        let groupedByPage = Dictionary(grouping: lines, by: \.pageIndex)
        for pageNum in groupedByPage.keys.sorted() {
            let pageLines = groupedByPage[pageNum] ?? []
            var inFootnoteZone = false
            var currentMarker: String? = nil
            var currentText = ""

            func flushFootnote() {
                if let m = currentMarker, !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    footnotesByPage[pageNum, default: []].append(
                        FootnoteItem(marker: m, text: currentText.trimmingCharacters(in: .whitespacesAndNewlines), sourcePage: pageNum)
                    )
                }
                currentMarker = nil
                currentText = ""
            }

            for line in pageLines {
                let isBottomArea = line.normY > 0.65
                let isSmallerFont = line.fontSize < bodyFontSize * 0.92

                // Guard for two-column pages: when reading order jumps from Column 1 bottom back to Column 2 top (normY < 0.65),
                // immediately exit footnote zone so Column 2 body text is NEVER swallowed!
                if inFootnoteZone && !isBottomArea {
                    flushFootnote()
                    inFootnoteZone = false
                }

                if let (marker, rest) = matchFootnoteStart(line.text, allowBareDigit: isBottomArea && (isSmallerFont || line.isFromOCR || inFootnoteZone)),
                   isBottomArea && (isSmallerFont || line.isFromOCR || inFootnoteZone) {
                    flushFootnote()
                    inFootnoteZone = true
                    currentMarker = marker
                    currentText = rest
                    continue
                }

                // Cross-page footnote continuation
                if !inFootnoteZone && footnotesByPage[pageNum, default: []].isEmpty && isBottomArea && isSmallerFont,
                   var prevList = footnotesByPage[pageNum - 1],
                   let prevLast = prevList.last,
                   FootnoteEngine.isLikelyIncompleteFootnote(prevLast.text),
                   FootnoteEngine.stitchCrossPageFootnoteContinuation(previousPageFootnotes: &prevList, continuationText: line.text) {
                    footnotesByPage[pageNum - 1] = prevList
                    continue
                }

                if inFootnoteZone && isBottomArea && (isSmallerFont || line.isFromOCR) {
                    currentText = joinLineTexts(currentText, line.text)
                    continue
                }

                if inFootnoteZone {
                    flushFootnote()
                    inFootnoteZone = false
                }
                body.append(line)
            }
            flushFootnote()
        }

        return (body, footnotesByPage)
    }

    static func matchFootnoteStart(_ text: String, allowBareDigit: Bool = false) -> (marker: String, rest: String)? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Pre-clean leading HTML <sup> or PaddleOCR LaTeX superscript ($^{[1]}$, $^{\text{①}}$, $^{1}$) or [[fn:1]]
        let leadingWrappers: [(String, String)] = [
            (#"^<sup[^>]*>\s*([^<]{1,8})\s*</sup>\s*"#, "[$1] "),
            (#"^\$\s*\^?\s*\{\s*(?:\\(?:text|mathrm|mathbf|rm|mbox)\s*\{\s*)?([①-⑳㉑-㊿]|\[\d{1,3}\]|\d{1,3})\s*\}?\s*\}\s*\$\s*"#, "[$1] "),
            (#"^\[\[fn:(?:p\d+_)?(\d{1,3}|[①-⑳㉑-㊿])\]\]\s*"#, "[$1] ")
        ]
        for (pat, tpl) in leadingWrappers {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               rx.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil {
                trimmed = rx.stringByReplacingMatches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed), withTemplate: tpl)
                    .replacingOccurrences(of: "[[", with: "[")
                    .replacingOccurrences(of: "]]", with: "]")
                break
            }
        }

        // Standard explicit footnote markers: [1], 〔1〕, 【1】, ①..㊿, (1), （1）, 注1：
        var patterns = [
            #"^[\[\〔【]\s*(\d{1,3}|[①-⑳㉑-㊿])\s*[\]\〕】]\s*(.+)$"#,
            #"^([①-⑳㉑-㊿])\s*(.+)$"#,
            #"^[（\(]\s*(\d{1,3})\s*[）\)]\s*(.+)$"#,
            #"^注\s*(\d{1,3})[：:\.\s、]+(.+)$"#
        ]
        if allowBareDigit {
            // Bare digit at start of a bottom-area / footnote-labeled line: "1. xxx", "1、xxx", "1) xxx", "1 xxx" (1..99 only, never 4-digit years)
            patterns.append(#"^(\d{1,2})\s*[\.．、\)]\s*(.+)$"#)
            patterns.append(#"^(\d{1,2})\s+([^\d\s].+)$"#)
        }

        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: [.dotMatchesLineSeparators]),
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges >= 3,
               let r1 = Range(match.range(at: 1), in: trimmed),
               let r2 = Range(match.range(at: 2), in: trimmed) {
                let marker = normalizeCircledNumber(String(trimmed[r1]))
                let rest = String(trimmed[r2]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty {
                    return (marker, rest)
                }
            }
        }
        return nil
    }

    static func normalizeCircledNumber(_ s: String) -> String {
        let map: [String: String] = [
            "①":"1","②":"2","③":"3","④":"4","⑤":"5","⑥":"6","⑦":"7","⑧":"8","⑨":"9","⑩":"10",
            "⑪":"11","⑫":"12","⑬":"13","⑭":"14","⑮":"15","⑯":"16","⑰":"17","⑱":"18","⑲":"19","⑳":"20",
            "㉑":"21","㉒":"22","㉓":"23","㉔":"24","㉕":"25","㉖":"26","㉗":"27","㉘":"28","㉙":"29","㉚":"30",
            "㉛":"31","㉜":"32","㉝":"33","㉞":"34","㉟":"35","㊱":"36","㊲":"37","㊳":"38","㊴":"39","㊵":"40",
            "㊶":"41","㊷":"42","㊸":"43","㊹":"44","㊺":"45","㊻":"46","㊼":"47","㊽":"48","㊾":"49","㊿":"50"
        ]
        return map[s] ?? s
    }

    // MARK: - Block Reconstruction (BoundingBox Paragraph Merging + Deferred Figures/Captions/Tables + Layout Quote Signal)

    private static func buildContentBlocks(
        from lines: [ExtractedLine],
        pageImages: [Int: [Data]],
        bodyFontSize: CGFloat,
        bodyLeftMargin: CGFloat,
        bodyRightEdge: CGFloat,
        settings: TypesettingSettings
    ) -> [ContentBlock] {
        var blocks: [ContentBlock] = []
        var pendingFloatingBlocks: [ContentBlock] = [] // Deferred figures/captions/tables so sentences are NEVER split in half!
        var usedImagePages: Set<Int> = []

        var bufferText = ""
        var bufferKind: BlockKind = .paragraph
        var bufferPage = 1
        var bufferOCR = false
        var bufferNote: String? = nil
        var bufferHasLayoutQuote = false
        var bufferLastRightEdge: CGFloat = 0.0

        func flushFloating() {
            guard !pendingFloatingBlocks.isEmpty else { return }
            blocks.append(contentsOf: pendingFloatingBlocks)
            pendingFloatingBlocks.removeAll()
        }

        func flushBuffer() {
            let trimmed = bufferText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                bufferText = ""
                flushFloating()
                return
            }

            var finalKind = bufferKind
            var finalNote = bufferNote

            if finalKind == .paragraph && settings.autoDetectKaitiQuotes && bufferHasLayoutQuote {
                if looksLikeLetter(trimmed) {
                    finalKind = .kaitiLetter
                    finalNote = "版式识别为书信"
                }
            }

            let tokenized = FootnoteEngine.tokenizePageInlineFootnotes(trimmed, pageNum: bufferPage)

            blocks.append(ContentBlock(
                kind: finalKind,
                text: tokenized,
                sourcePage: bufferPage,
                isFromOCR: bufferOCR,
                autoTagNote: finalNote,
                hasLayoutQuoteSignal: bufferHasLayoutQuote
            ))

            bufferText = ""
            bufferKind = .paragraph
            bufferNote = nil
            bufferHasLayoutQuote = false
            bufferLastRightEdge = 0.0
            flushFloating()
        }

        func emitOrDeferFloating(_ floatingBlock: ContentBlock) {
            let midSentence = !bufferText.isEmpty && !endsWithHardParagraphStop(bufferText)
            if midSentence {
                pendingFloatingBlocks.append(floatingBlock)
            } else {
                flushBuffer()
                blocks.append(floatingBlock)
            }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { i += 1; continue }

            // Attach page figures: defer until end of natural paragraph if currently mid-sentence!
            if !usedImagePages.contains(line.pageIndex), let imgs = pageImages[line.pageIndex], !imgs.isEmpty {
                usedImagePages.insert(line.pageIndex)
                for imgData in imgs {
                    emitOrDeferFloating(ContentBlock(
                        kind: .image,
                        text: "",
                        imageData: imgData,
                        imageCaption: nil,
                        sourcePage: line.pageIndex,
                        isFromOCR: line.isFromOCR,
                        autoTagNote: "自动提取版面图像"
                    ))
                }
            }

            // Detect tabular rows: defer until end of natural paragraph if mid-sentence!
            if isSimpleTableLine(text) {
                var tableRows: [[String]] = []
                let startPage = line.pageIndex
                while i < lines.count && isSimpleTableLine(lines[i].text) {
                    let cols = splitTableColumns(lines[i].text)
                    if cols.count >= 2 {
                        tableRows.append(cols)
                    }
                    i += 1
                }
                if tableRows.count >= 2 {
                    emitOrDeferFloating(ContentBlock(
                        kind: .table,
                        text: "表格（\(tableRows.count) 行）",
                        tableRows: normalizeTableRows(tableRows),
                        sourcePage: startPage,
                        isFromOCR: line.isFromOCR,
                        autoTagNote: "自动识别为原生表格"
                    ))
                    continue
                }
            }

            // Classify current line
            let (lineKind, note, hasLayoutQuote) = classifyLine(
                line,
                bodyFontSize: bodyFontSize,
                bodyLeftMargin: bodyLeftMargin,
                autoDetectKaiti: settings.autoDetectKaitiQuotes
            )

            // Captions (图X / 表X / 注：): defer if currently mid-sentence so caption NEVER splits a sentence!
            if lineKind == .caption {
                emitOrDeferFloating(ContentBlock(
                    kind: .caption,
                    text: text,
                    sourcePage: line.pageIndex,
                    isFromOCR: line.isFromOCR,
                    autoTagNote: note
                ))
                i += 1
                continue
            }

            // Headings always start a new section
            if lineKind == .heading1 || lineKind == .heading2 || lineKind == .heading3 {
                flushBuffer()
                blocks.append(ContentBlock(
                    kind: lineKind,
                    text: text,
                    sourcePage: line.pageIndex,
                    isFromOCR: line.isFromOCR,
                    autoTagNote: note
                ))
                i += 1
                continue
            }

            // Coordinate-driven paragraph boundary detection (boundingBox):
            // Open new <p> when: (1) ~2-char first-line indent, OR (2) previous line stopped short of right edge AND ended a sentence.
            // Keep stitching across lines AND across pages when previous line reached near right edge without terminal stop!
            let lineRightEdge = line.normX + line.normWidth
            let startsNewIndent = (line.normX - bodyLeftMargin) > 0.028 && lineKind == .paragraph
            let sameStyle = (bufferKind == lineKind)
            let previousEndedSentence = endsWithHardParagraphStop(bufferText)
            let prevReachedRightEdge = bufferLastRightEdge >= (bodyRightEdge - 0.055)

            if bufferText.isEmpty {
                bufferText = text
                bufferKind = lineKind
                bufferPage = line.pageIndex
                bufferOCR = line.isFromOCR
                bufferNote = note
                bufferHasLayoutQuote = hasLayoutQuote
                bufferLastRightEdge = lineRightEdge
            } else if sameStyle && !startsNewIndent && (!previousEndedSentence || prevReachedRightEdge) {
                bufferText = joinLineTexts(bufferText, text)
                bufferLastRightEdge = lineRightEdge
                if line.isFromOCR { bufferOCR = true }
                if hasLayoutQuote { bufferHasLayoutQuote = true }
            } else {
                flushBuffer()
                bufferText = text
                bufferKind = lineKind
                bufferPage = line.pageIndex
                bufferOCR = line.isFromOCR
                bufferNote = note
                bufferHasLayoutQuote = hasLayoutQuote
                bufferLastRightEdge = lineRightEdge
            }

            i += 1
        }
        flushBuffer()

        // Also append any images from image-only pages (pages that had zero text lines)
        for pageNum in pageImages.keys.sorted() where !usedImagePages.contains(pageNum) {
            for imgData in pageImages[pageNum] ?? [] {
                blocks.append(ContentBlock(
                    kind: .image,
                    text: "",
                    imageData: imgData,
                    imageCaption: nil,
                    sourcePage: pageNum,
                    isFromOCR: false,
                    autoTagNote: "整页图版"
                ))
            }
        }

        return blocks
    }

    private static func classifyLine(
        _ line: ExtractedLine,
        bodyFontSize: CGFloat,
        bodyLeftMargin: CGFloat,
        autoDetectKaiti: Bool
    ) -> (BlockKind, String?, Bool) {
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Caption detection (图 1 / 表 2 / 注： / Fig. 1)
        if text.count < 85 && (text.hasPrefix("注：") || text.hasPrefix("注:") || text.range(of: #"^(?:图|表|插图|附表|Fig\.?|Figure|Table)\s*[\d一二三四五六七八九十]+[\.\-—：:\s]?"#, options: [.regularExpression, .caseInsensitive]) != nil) {
            return (.caption, "图注/表注", false)
        }

        // Chapter / section regex headings
        if text.count < 60 {
            if matchesLevel1Heading(text) {
                return (.heading1, "标题规则", false)
            }
            if matchesLevel2Heading(text) {
                return (.heading2, "小节规则", false)
            }
            if !line.isFromOCR && line.fontSize >= bodyFontSize * 1.32 && !endsWithHardParagraphStop(text) {
                return (.heading1, "大字号标题", false)
            }
            if !line.isFromOCR && line.fontSize >= bodyFontSize * 1.15 && line.isBold && text.count < 42 && !endsWithHardParagraphStop(text) {
                return (.heading2, "粗体小标题", false)
            }
        }

        // Layout-grounded Kaiti / Fangsong font or overall indented block quote
        let indentDelta = line.normX - bodyLeftMargin
        let hasSmallerQuoteFont = !line.isFromOCR && line.fontSize < bodyFontSize * 0.94 && indentDelta > 0.03
        let hasOverallIndent = indentDelta > 0.055 && line.normWidth < 0.72 && text.count > 12
        let hasLayoutQuote = line.isKaitiOrFangsong || hasOverallIndent || hasSmallerQuoteFont

        if autoDetectKaiti && hasLayoutQuote {
            return (.kaitiQuote, line.isKaitiOrFangsong ? "版式楷体/仿宋" : "版式缩进引文", true)
        }

        return (.paragraph, nil, hasLayoutQuote)
    }

    // MARK: - Text Joining Helpers

    static func joinLineTexts(_ prev: String, _ next: String) -> String {
        let p = prev.trimmingCharacters(in: .whitespaces)
        let n = next.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return n }
        guard !n.isEmpty else { return p }

        // English hyphenation removal: "histor-" + "ical" -> "historical"
        if p.hasSuffix("-"), let first = n.first, first.isASCII && first.isLetter {
            return String(p.dropLast()) + n
        }

        // CJK characters don't need spaces between wrapped lines
        if let lastP = p.last, let firstN = n.first, isCJK(lastP) || isCJK(firstN) {
            return p + n
        }
        return p + " " + n
    }

    private static func isCJK(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) ||
               (0x3400...0x4DBF).contains(scalar.value) ||
               (0x3000...0x303F).contains(scalar.value) ||
               (0xFF00...0xFFEF).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    private static func endsWithHardParagraphStop(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return true }
        let stops: Set<Character> = ["。", "！", "？", "…", "”", "』", "」", ".", "!", "?"]
        return stops.contains(last)
    }

    private static func shouldForceJoinShortContinuation(_ prev: String, next: String) -> Bool {
        // If previous ended with a quote/period inside a short line that clearly continues? Usually false.
        return false
    }

    static func looksLikeLetter(_ text: String) -> Bool {
        let letterOpeners = ["赐鉴：", "敬启者：", "台鉴：", "惠鉴：", "尊鉴：", "道鉴：", "亲爱的", "敬爱的", "Dear "]
        let letterClosers = ["此致", "敬礼", "顿首", "谨上", "拜上", "顺颂", "即颂", "敬上", "Yours sincerely", "Sincerely,"]
        let hasOpener = letterOpeners.contains { text.contains($0) }
        let hasCloser = letterClosers.contains { text.contains($0) }
        return hasOpener || (hasCloser && text.count > 40)
    }

    static func tokenizeInlineFootnotes(_ text: String) -> String {
        // First strip PaddleOCR-VL LaTeX superscript wrappers ($^{[2]}$, $^{\text{①}}$, $^{2}$, <sup>2</sup>)
        var result = TextFidelityEngine.cleanPaddleLaTeXFootnotes(text)
        // Convert remaining plain [1] or ① to [[fn:1]]
        let circled = ["①":"1","②":"2","③":"3","④":"4","⑤":"5","⑥":"6","⑦":"7","⑧":"8","⑨":"9","⑩":"10",
                       "⑪":"11","⑫":"12","⑬":"13","⑭":"14","⑮":"15","⑯":"16","⑰":"17","⑱":"18","⑲":"19","⑳":"20"]
        for (sym, num) in circled {
            result = result.replacingOccurrences(of: sym, with: "[[fn:\(num)]]")
        }
        if let regex = try? NSRegularExpression(pattern: #"\[(\d{1,3})\]"#) {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "[[fn:$1]]"
            )
        }
        // Final pass to strip any residual LaTeX wrapper around newly tokenized [[fn:N]]
        return TextFidelityEngine.cleanPaddleLaTeXFootnotes(result)
    }

    // MARK: - Headings & Tables Helpers

    static func matchesLevel1Heading(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && t.count <= 80 else { return false }
        // Never treat printed TOC dot-leader lines ("ONE: History Comes Knocking . . . 1") as real chapters
        if ClutterCleaner.isPrintedTOCDotLeader(t) || ClutterCleaner.isGalleyProofSlug(t) { return false }
        let patterns = [
            #"^第[一二三四五六七八九十百千万零〇\d]+[卷编部篇章节回](?:[\s　：:\.].*)?$"#,
            #"^(?:序言|序论|前言|自序|导论|引言|绪论|引论|结语|结论|后记|跋|附录|参考文献|索引)(?:[\s　：:].*)?$"#,
            #"^(?:Chapter|CHAPTER|Part|PART|Book|BOOK)\s+(?:\d{1,3}|[IVXLCDM]{1,7}|One|Two|Three|Four|Five|Six|Seven|Eight|Nine|Ten|Eleven|Twelve|Thirteen|Fourteen|Fifteen|Sixteen|Seventeen|Eighteen|Nineteen|Twenty(?:[\s\-]+(?:One|Two|Three|Four|Five|Six|Seven|Eight|Nine))?|Thirty(?:[\s\-]+(?:One|Two|Three|Four|Five|Six|Seven|Eight|Nine))?|Forty(?:[\s\-]+(?:One|Two|Three|Four|Five|Six|Seven|Eight|Nine))?|Fifty)(?:[\s:\.\-—].*)?$"#,
            #"^(?:PREFACE|PROLOGUE|INTRODUCTION|FOREWORD|EPILOGUE|AFTERWORD|CONCLUSION|ACKNOWLEDGMENTS|ACKNOWLEDGEMENTS|NOTES|ENDNOTES|APPENDIX(?:\s+[A-Z0-9]+)?|BIBLIOGRAPHY|IMAGE\s+CREDITS|INDEX)(?:[\s:\.\-—].*)?$"#
        ]
        return patterns.contains { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    static func matchesLevel2Heading(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && t.count <= 80 else { return false }
        if ClutterCleaner.isPrintedTOCDotLeader(t) || ClutterCleaner.isGalleyProofSlug(t) { return false }
        let patterns = [
            #"^[一二三四五六七八九十]+、.{1,35}$"#,
            #"^第[一二三四五六七八九十\d]+节(?:[\s　：:].*)?$"#,
            #"^\d+\.\d+(?:\.\d+)?\s+.{1,55}$"#,
            #"^(?:Section|SECTION)\s+(?:\d+|[IVXLCDM]+)(?:[\s:\.\-].*)?$"#
        ]
        return patterns.contains { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    private static func isSimpleTableLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 5 else { return false }
        if trimmed.contains("\t") {
            return trimmed.components(separatedBy: "\t").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count >= 3
        }
        let parts = trimmed.components(separatedBy: "   ").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return parts.count >= 3
    }

    private static func splitTableColumns(_ text: String) -> [String] {
        if text.contains("\t") {
            return text.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return text.components(separatedBy: "   ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func normalizeTableRows(_ rows: [[String]]) -> [[String]] {
        let maxCols = rows.map(\.count).max() ?? 1
        return rows.map { row in
            if row.count < maxCols {
                return row + Array(repeating: "", count: maxCols - row.count)
            }
            return row
        }
    }

    // MARK: - Outline & Chapter Splitting

    private static func collectOutline(node: PDFOutline, level: Int, document: PDFDocument, into list: inout [OutlineEntry]) {
        if level > 0, let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            var pageIdx = 1
            if let destPage = node.destination?.page {
                pageIdx = document.index(for: destPage) + 1
            } else if let action = node.action as? PDFActionGoTo, let destPage = action.destination.page {
                pageIdx = document.index(for: destPage) + 1
            }
            list.append(OutlineEntry(title: label, level: min(3, max(1, level)), pageIndex: pageIdx))
        }
        for i in 0..<node.numberOfChildren {
            if let child = node.child(at: i) {
                collectOutline(node: child, level: level + 1, document: document, into: &list)
            }
        }
    }

    private static func splitIntoChapters(
        blocks: [ContentBlock],
        footnotesByPage: [Int: [FootnoteItem]],
        outline: [OutlineEntry],
        bookTitle: String
    ) -> [BookChapter] {
        // Strategy A: Use PDF Outline bookmarks when available and reasonable
        let usableOutline = outline.filter { $0.pageIndex >= 1 }.sorted { $0.pageIndex < $1.pageIndex }
        if usableOutline.count >= 2 {
            var chapters: [BookChapter] = []
            for (idx, entry) in usableOutline.enumerated() {
                let startPage = entry.pageIndex
                let endPage = (idx + 1 < usableOutline.count) ? max(startPage, usableOutline[idx + 1].pageIndex - 1) : Int.max

                let chBlocks = blocks.filter { $0.sourcePage >= startPage && $0.sourcePage <= endPage }
                var chFootnotes: [FootnoteItem] = []
                for p in footnotesByPage.keys.sorted() where p >= startPage && p <= endPage {
                    chFootnotes.append(contentsOf: footnotesByPage[p] ?? [])
                }

                if !chBlocks.isEmpty || idx == 0 {
                    chapters.append(BookChapter(
                        title: entry.title,
                        level: entry.level,
                        blocks: chBlocks,
                        footnotes: chFootnotes
                    ))
                }
            }
            if !chapters.isEmpty { return chapters }
        }

        // Strategy B: Split on heading1 blocks automatically
        var chapters: [BookChapter] = []
        var currentTitle = bookTitle.isEmpty ? "正文" : "前言 / 卷首"
        var currentLevel = 1
        var currentBlocks: [ContentBlock] = []
        var coveredPages: Set<Int> = []

        func flushChapter() {
            guard !currentBlocks.isEmpty else { return }
            var chFootnotes: [FootnoteItem] = []
            for p in coveredPages.sorted() {
                chFootnotes.append(contentsOf: footnotesByPage[p] ?? [])
            }
            chapters.append(BookChapter(
                title: currentTitle,
                level: currentLevel,
                blocks: currentBlocks,
                footnotes: chFootnotes
            ))
            currentBlocks = []
            coveredPages = []
        }

        for block in blocks {
            if block.kind == .heading1 {
                flushChapter()
                currentTitle = block.text
                currentLevel = 1
                coveredPages.insert(block.sourcePage)
            } else {
                currentBlocks.append(block)
                coveredPages.insert(block.sourcePage)
            }
        }
        flushChapter()

        return chapters
    }

    // MARK: - Image / Figure Extraction (Full-Page Plates + Mixed XObjects + Scanned Figure Bands)

    private static func detectAndExtractFigures(page: PDFPage, lines: [ExtractedLine], isOCRPage: Bool, settings: TypesettingSettings) -> [Data] {
        let maxW = settings.compressImagesForSendToKindle ? settings.maxImageWidth : 1800
        let quality: CGFloat = settings.compressImagesForSendToKindle ? 0.80 : 0.90

        // Case 1: Pure illustration / plate / formula page (very little text)
        if lines.count <= 3 {
            if let cgImage = renderPageCGImage(page: page, scale: 1.8), !isMostlyBlankImage(cgImage),
               let jpeg = encodeJPEG(cgImage: cgImage, maxWidth: maxW, quality: quality) {
                return [jpeg]
            }
            return []
        }

        // Case 2: Mixed text + image page -> extract embedded raster XObject images (JPEG + Flate/raw RGB/Gray)
        let xObjImages = extractEmbeddedXObjectImages(from: page, maxWidth: maxW, quality: quality, skipFullPageScans: isOCRPage)
        if !xObjImages.isEmpty {
            return xObjImages
        }

        // Case 3: Scanned page with mixed text + embedded illustration band (crop non-text artwork gaps >= 24% page height)
        if isOCRPage {
            return detectAndCropScannedFigureBands(page: page, lines: lines, maxWidth: maxW, quality: quality)
        }
        return []
    }

    private static func detectAndCropScannedFigureBands(page: PDFPage, lines: [ExtractedLine], maxWidth: Int, quality: CGFloat) -> [Data] {
        let bodyLines = lines.filter { $0.normY > 0.06 && $0.normY < 0.94 }.sorted { $0.normY < $1.normY }
        guard !bodyLines.isEmpty else { return [] }

        var gaps: [(CGFloat, CGFloat)] = []
        var cursorY: CGFloat = 0.08
        for l in bodyLines {
            if l.normY - cursorY >= 0.24 {
                gaps.append((cursorY, l.normY))
            }
            cursorY = max(cursorY, l.normY + l.normHeight)
        }
        if 0.92 - cursorY >= 0.24 {
            gaps.append((cursorY, 0.92))
        }
        guard !gaps.isEmpty, let fullCG = renderPageCGImage(page: page, scale: 2.0) else { return [] }

        let imgW = CGFloat(fullCG.width)
        let imgH = CGFloat(fullCG.height)
        var results: [Data] = []
        for (topNorm, bottomNorm) in gaps {
            let cropRect = CGRect(
                x: imgW * 0.05,
                y: imgH * topNorm,
                width: imgW * 0.90,
                height: imgH * max(0.05, bottomNorm - topNorm)
            ).integral
            if let cropped = fullCG.cropping(to: cropRect), !isMostlyBlankImage(cropped),
               let jpeg = encodeJPEG(cgImage: cropped, maxWidth: maxWidth, quality: quality) {
                results.append(jpeg)
            }
        }
        return results
    }

    private static func extractEmbeddedXObjectImages(from page: PDFPage, maxWidth: Int, quality: CGFloat, skipFullPageScans: Bool) -> [Data] {
        guard let pageRef = page.pageRef, let pageDict = pageRef.dictionary else { return [] }
        var resourcesDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDict, "Resources", &resourcesDict), let res = resourcesDict else { return [] }
        var xObjectDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(res, "XObject", &xObjectDict), let xObjs = xObjectDict else { return [] }

        let pageBounds = page.bounds(for: .mediaBox)
        let pageAspect = pageBounds.height > 0 ? Double(pageBounds.width / pageBounds.height) : 0.7

        struct ExtractCtx {
            var images: [Data] = []
            let skipFullPageScans: Bool
            let pageAspect: Double
            let maxWidth: Int
            let quality: CGFloat
        }
        let context = UnsafeMutablePointer<ExtractCtx>.allocate(capacity: 1)
        context.initialize(to: ExtractCtx(skipFullPageScans: skipFullPageScans, pageAspect: pageAspect, maxWidth: maxWidth, quality: quality))
        defer {
            context.deallocate()
        }

        CGPDFDictionaryApplyFunction(xObjs, { _, object, info in
            guard let info = info else { return }
            let ctxPtr = info.assumingMemoryBound(to: ExtractCtx.self)
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let pdfStream = stream,
                  let dict = CGPDFStreamGetDictionary(pdfStream) else { return }

            var subtype: UnsafePointer<Int8>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtype),
                  let st = subtype, String(cString: st) == "Image" else { return }

            var width: CGPDFInteger = 0
            var height: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(dict, "Width", &width)
            CGPDFDictionaryGetInteger(dict, "Height", &height)
            guard width >= 140 && height >= 140 else { return }
            let aspect = max(Double(width) / Double(height), Double(height) / Double(width))
            guard aspect <= 6.5 else { return }

            // On scanned OCR pages, skip the full-page scanned background image itself
            if ctxPtr.pointee.skipFullPageScans {
                let imgRatio = Double(width) / Double(height)
                if width >= 900 && height >= 1100 && abs(imgRatio - ctxPtr.pointee.pageAspect) < 0.14 {
                    return
                }
            }

            var format: CGPDFDataFormat = .raw
            guard let cfData = CGPDFStreamCopyData(pdfStream, &format) else { return }
            let rawData = cfData as Data
            if format == .jpegEncoded || format == .JPEG2000 {
                if let nsImg = NSImage(data: rawData),
                   let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   !PDFExtractionEngine.isMostlyBlankImage(cgImg),
                   let jpeg = PDFExtractionEngine.encodeJPEG(cgImage: cgImg, maxWidth: ctxPtr.pointee.maxWidth, quality: ctxPtr.pointee.quality) {
                    ctxPtr.pointee.images.append(jpeg)
                }
            } else if format == .raw {
                var bpc: CGPDFInteger = 8
                CGPDFDictionaryGetInteger(dict, "BitsPerComponent", &bpc)
                guard bpc == 8 else { return }
                let w = Int(width), h = Int(height)
                let expectedRGB = w * h * 3
                let expectedGray = w * h
                let components: Int
                let colorSpace: CGColorSpace
                if rawData.count >= expectedRGB {
                    components = 3
                    colorSpace = CGColorSpaceCreateDeviceRGB()
                } else if rawData.count >= expectedGray {
                    components = 1
                    colorSpace = CGColorSpaceCreateDeviceGray()
                } else {
                    return
                }
                if let provider = CGDataProvider(data: rawData as CFData),
                   let cgImg = CGImage(
                       width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * components,
                       bytesPerRow: w * components, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                   ),
                   !PDFExtractionEngine.isMostlyBlankImage(cgImg),
                   let jpeg = PDFExtractionEngine.encodeJPEG(cgImage: cgImg, maxWidth: ctxPtr.pointee.maxWidth, quality: ctxPtr.pointee.quality) {
                    ctxPtr.pointee.images.append(jpeg)
                }
            }
        }, context)

        return context.pointee.images
    }

    private static func isMostlyBlankImage(_ cgImage: CGImage) -> Bool {
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 255, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: colorSpace, bitmapInfo: 0) else {
            return true
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let darkCount = pixels.filter { $0 < 235 }.count
        return Double(darkCount) / Double(w * h) < 0.025
    }

    static func renderPageCGImage(page: PDFPage, scale: CGFloat) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    static func renderPageJPEG(page: PDFPage, maxWidth: Int, quality: CGFloat) -> Data? {
        guard let cgImage = renderPageCGImage(page: page, scale: 2.0) else { return nil }
        return encodeJPEG(cgImage: cgImage, maxWidth: maxWidth, quality: quality)
    }

    static func encodeJPEG(cgImage: CGImage, maxWidth: Int, quality: CGFloat) -> Data? {
        let origW = cgImage.width
        let origH = cgImage.height
        let targetCG: CGImage

        if origW > maxWidth && maxWidth > 100 {
            let ratio = CGFloat(maxWidth) / CGFloat(origW)
            let newH = max(1, Int(CGFloat(origH) * ratio))
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil,
                width: maxWidth,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: maxWidth, height: newH))
                targetCG = ctx.makeImage() ?? cgImage
            } else {
                targetCG = cgImage
            }
        } else {
            targetCG = cgImage
        }

        let rep = NSBitmapImageRep(cgImage: targetCG)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    // MARK: - Statistics & Language

    private static func estimateDominantFontSize(_ lines: [ExtractedLine]) -> CGFloat {
        var hist: [CGFloat: Int] = [:]
        for l in lines where l.text.count > 8 {
            let bucket = (l.fontSize * 2).rounded() / 2
            hist[bucket, default: 0] += l.text.count
        }
        return hist.max(by: { $0.value < $1.value })?.key ?? 11.0
    }

    private static func estimateDominantLeftMargin(_ lines: [ExtractedLine]) -> CGFloat {
        var hist: [Int: Int] = [:]
        for l in lines where l.text.count > 10 && !l.isVertical {
            let bucket = Int((l.normX * 100).rounded())
            hist[bucket, default: 0] += 1
        }
        let bestBucket = hist.max(by: { $0.value < $1.value })?.key ?? 12
        return CGFloat(bestBucket) / 100.0
    }

    private static func estimateDominantRightEdge(_ lines: [ExtractedLine]) -> CGFloat {
        var hist: [Int: Int] = [:]
        for l in lines where l.text.count > 12 && !l.isVertical {
            let right = min(1.0, l.normX + l.normWidth)
            let bucket = Int((right * 100).rounded())
            hist[bucket, default: 0] += 1
        }
        let bestBucket = hist.max(by: { $0.value < $1.value })?.key ?? 88
        return CGFloat(bestBucket) / 100.0
    }

    private static func detectLanguage(_ text: String) -> String {
        var cjk = 0
        var latin = 0
        for ch in text {
            if isCJK(ch) { cjk += 1 }
            else if ch.isASCII && ch.isLetter { latin += 1 }
        }
        if cjk > latin { return "zh-CN" }
        return "en"
    }
}
