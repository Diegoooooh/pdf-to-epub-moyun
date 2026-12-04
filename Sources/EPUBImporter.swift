import Foundation
import AppKit

/// 基于 macOS 原生 XMLDocument DOM 树的完整 EPUB 2 / EPUB 3 解析引擎
/// 彻底解决 Calibre/Sigil/Kindle 电子书的多层嵌套 <div> 正则截断问题，
/// 并完整支持 <ul>/<ol>/<li> 列表、<hr> 分隔线、<svg><image> 嵌图及 EPUB 3 弹窗脚注双向还原
enum EPUBImporter {

    enum ImportError: LocalizedError {
        case unzipFailed(String)
        case missingOPF
        case emptyBook

        var errorDescription: String? {
            switch self {
            case .unzipFailed(let msg): return "解压 EPUB 文件失败：\(msg)"
            case .missingOPF: return "未在 EPUB 中找到有效的 content.opf 配置文件。"
            case .emptyBook: return "该 EPUB 文件未包含可编辑的章节内容。"
            }
        }
    }

    static func importProject(
        from epubURL: URL,
        settings: TypesettingSettings,
        progressHandler: @escaping (ExtractionProgress) -> Void
    ) throws -> BookProject {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("MoYunEPUB_Import_\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        progressHandler(ExtractionProgress(currentPage: 0, totalPages: 1, stageDescription: "正在解压 EPUB 文件..."))
        try runUnzip(epubURL: epubURL, to: tempDir)

        let opfURL = try locateOPF(in: tempDir)
        let opfDir = opfURL.deletingLastPathComponent()
        let opfContent = (try? String(contentsOf: opfURL, encoding: .utf8)) ?? ""

        var project = BookProject()
        project.sourcePDFPath = epubURL.path
        project.settings = settings

        let parsedTitle = firstTagContent(in: opfContent, tag: "dc:title") ?? firstTagContent(in: opfContent, tag: "title")
        project.title = (parsedTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? decodeHTMLEntities(parsedTitle!.trimmingCharacters(in: .whitespacesAndNewlines))
            : epubURL.deletingPathExtension().lastPathComponent
        project.author = decodeHTMLEntities(firstTagContent(in: opfContent, tag: "dc:creator") ?? "佚名").trimmingCharacters(in: .whitespacesAndNewlines)
        project.publisher = decodeHTMLEntities(firstTagContent(in: opfContent, tag: "dc:publisher") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        project.bookDescription = decodeHTMLEntities(firstTagContent(in: opfContent, tag: "dc:description") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        project.language = (firstTagContent(in: opfContent, tag: "dc:language") ?? "zh-CN").trimmingCharacters(in: .whitespacesAndNewlines)

        if opfContent.contains("page-progression-direction=\"rtl\"") {
            project.settings.writingMode = .verticalRTL
        }

        let manifest = parseManifest(opfContent)
        let spineIDs = parseSpineIDs(opfContent)

        if let coverItem = findCoverItem(opfContent: opfContent, manifest: manifest) {
            let coverFileURL = opfDir.appendingPathComponent(coverItem.href)
            if let data = try? Data(contentsOf: coverFileURL) {
                project.coverImageData = data
            }
        }

        let tocMap = parseTOCTitleMap(opfDir: opfDir, manifest: manifest)

        var chapters: [BookChapter] = []
        let totalItems = max(1, spineIDs.count)

        for (idx, idref) in spineIDs.enumerated() {
            autoreleasepool {
                progressHandler(ExtractionProgress(
                    currentPage: idx + 1,
                    totalPages: totalItems,
                    stageDescription: "正在 DOM 解析第 \(idx + 1) / \(totalItems) 个章节文件..."
                ))

                guard let item = manifest[idref] else { return }
                let lowerHref = item.href.lowercased()
                if item.properties.contains("nav") || lowerHref.contains("cover.xhtml") || lowerHref.contains("titlepage.xhtml") {
                    return
                }

                let chapterURL = opfDir.appendingPathComponent(item.href)
                guard let xhtml = try? String(contentsOf: chapterURL, encoding: .utf8) else { return }

                let (blocks, footnotes, firstHeading) = parseChapterDOM(
                    xhtml,
                    chapterDir: chapterURL.deletingLastPathComponent(),
                    pageIndex: idx + 1
                )

                guard !blocks.isEmpty || !footnotes.isEmpty else { return }

                let normHref = normalizeHref(item.href)
                let tocInfo = tocMap[normHref] ?? tocMap[URL(fileURLWithPath: item.href).lastPathComponent.lowercased()]
                let chTitle = tocInfo?.title ?? firstHeading ?? "第 \(chapters.count + 1) 章"
                let chLevel = tocInfo?.level ?? 1

                chapters.append(BookChapter(
                    title: chTitle,
                    level: chLevel,
                    blocks: blocks,
                    footnotes: footnotes
                ))
            }
        }

        guard !chapters.isEmpty else {
            throw ImportError.emptyBook
        }

        project.chapters = chapters
        project.totalPages = chapters.count
        project.textPageCount = chapters.count
        project.ocrPageCount = 0
        return project
    }

    // MARK: - DOM Tree Chapter Parser (Zero Nested-Div Truncation!)

    private static func parseChapterDOM(
        _ xhtml: String,
        chapterDir: URL,
        pageIndex: Int
    ) -> (blocks: [ContentBlock], footnotes: [FootnoteItem], firstHeading: String?) {
        // Parse with XMLDocument (try strict XML first, then tidyHTML fallback for messy EPUB 2 HTML)
        let doc: XMLDocument
        if let xmlDoc = try? XMLDocument(xmlString: xhtml, options: [.nodeLoadExternalEntitiesNever]) {
            doc = xmlDoc
        } else if let htmlDoc = try? XMLDocument(xmlString: xhtml, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]) {
            doc = htmlDoc
        } else {
            let fallback = cleanInlineText(xhtml)
            let blocks = fallback.isEmpty ? [] : [ContentBlock(kind: .paragraph, text: fallback, sourcePage: pageIndex)]
            return (blocks, [], nil)
        }

        guard let bodyElement = findFirstElement(named: "body", in: doc.rootElement()) ?? doc.rootElement() else {
            return ([], [], nil)
        }

        // Pass 1: Collect all footnote elements (<aside epub:type="footnote"> or inside <section class="footnotes">)
        var footnotes: [FootnoteItem] = []
        var fnIDToMarker: [String: String] = [:]
        var footnoteNodes: Set<ObjectIdentifier> = []

        collectFootnotesFromDOM(
            node: bodyElement,
            insideFootnoteSection: false,
            footnotes: &footnotes,
            idMap: &fnIDToMarker,
            skipNodes: &footnoteNodes
        )

        // Pass 2: Walk DOM tree recursively in document order
        var blocks: [ContentBlock] = []
        var firstHeading: String? = nil

        walkDOMElement(
            bodyElement,
            chapterDir: chapterDir,
            pageIndex: pageIndex,
            fnIDToMarker: fnIDToMarker,
            skipNodes: footnoteNodes,
            blocks: &blocks,
            firstHeading: &firstHeading
        )

        return (blocks, footnotes, firstHeading)
    }

    private static func collectFootnotesFromDOM(
        node: XMLElement,
        insideFootnoteSection: Bool,
        footnotes: inout [FootnoteItem],
        idMap: inout [String: String],
        skipNodes: inout Set<ObjectIdentifier>
    ) {
        let tag = localName(node)
        let cls = (node.attribute(forName: "class")?.stringValue ?? "").lowercased()
        let epubType = (node.attribute(forName: "epub:type")?.stringValue ?? node.attribute(forName: "type")?.stringValue ?? "").lowercased()

        let isFnSection = (tag == "section" || tag == "div") && (epubType.contains("footnote") || cls.contains("footnotes"))
        if isFnSection {
            skipNodes.insert(ObjectIdentifier(node))
        }

        let isFnItem = (tag == "aside" && (epubType.contains("footnote") || cls.contains("footnote")))
            || (insideFootnoteSection && (tag == "aside" || tag == "div" || tag == "li") && node.attribute(forName: "id") != nil)

        if isFnItem {
            skipNodes.insert(ObjectIdentifier(node))
            let id = node.attribute(forName: "id")?.stringValue ?? ""
            let fullText = extractPlainText(from: node, fnIDToMarker: [:]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !fullText.isEmpty {
                let nextNum = "\(footnotes.count + 1)"
                if let parsed = PDFExtractionEngine.matchFootnoteStart(fullText) {
                    if !id.isEmpty { idMap[id] = parsed.marker }
                    footnotes.append(FootnoteItem(marker: parsed.marker, text: parsed.rest))
                } else {
                    if !id.isEmpty { idMap[id] = nextNum }
                    footnotes.append(FootnoteItem(marker: nextNum, text: fullText))
                }
            }
            return
        }

        for child in (node.children ?? []) {
            if let elem = child as? XMLElement {
                collectFootnotesFromDOM(
                    node: elem,
                    insideFootnoteSection: insideFootnoteSection || isFnSection,
                    footnotes: &footnotes,
                    idMap: &idMap,
                    skipNodes: &skipNodes
                )
            }
        }
    }

    private static func walkDOMElement(
        _ elem: XMLElement,
        chapterDir: URL,
        pageIndex: Int,
        fnIDToMarker: [String: String],
        skipNodes: Set<ObjectIdentifier>,
        blocks: inout [ContentBlock],
        firstHeading: inout String?
    ) {
        if skipNodes.contains(ObjectIdentifier(elem)) { return }

        let tag = localName(elem)
        let cls = (elem.attribute(forName: "class")?.stringValue ?? "").lowercased()

        switch tag {
        case "h1":
            let text = extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
            if !text.isEmpty {
                if firstHeading == nil {
                    firstHeading = text
                } else {
                    blocks.append(ContentBlock(kind: .heading1, text: text, sourcePage: pageIndex))
                }
            }

        case "h2":
            let text = extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
            if !text.isEmpty {
                blocks.append(ContentBlock(kind: .heading2, text: text, sourcePage: pageIndex))
            }

        case "h3", "h4":
            let text = extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
            if !text.isEmpty {
                blocks.append(ContentBlock(kind: .heading3, text: text, sourcePage: pageIndex))
            }

        case "blockquote":
            let text = extractMultiParagraphText(from: elem, fnIDToMarker: fnIDToMarker)
            if !text.isEmpty {
                blocks.append(ContentBlock(kind: .kaitiQuote, text: text, sourcePage: pageIndex))
            }

        case "hr":
            blocks.append(ContentBlock(kind: .divider, text: "", sourcePage: pageIndex))

        case "figure":
            if let imgData = findAndLoadImage(in: elem, chapterDir: chapterDir) {
                let capElem = findFirstElement(named: "figcaption", in: elem)
                let capText = capElem.map { extractPlainText(from: $0, fnIDToMarker: fnIDToMarker) }
                blocks.append(ContentBlock(kind: .image, text: "", imageData: imgData, imageCaption: capText, sourcePage: pageIndex))
            }

        case "img":
            if let src = elem.attribute(forName: "src")?.stringValue,
               let data = loadImage(src: src, chapterDir: chapterDir) {
                let alt = elem.attribute(forName: "alt")?.stringValue
                blocks.append(ContentBlock(kind: .image, text: "", imageData: data, imageCaption: alt, sourcePage: pageIndex))
            }

        case "svg":
            if let imgData = findAndLoadImage(in: elem, chapterDir: chapterDir) {
                blocks.append(ContentBlock(kind: .image, text: "", imageData: imgData, imageCaption: nil, sourcePage: pageIndex))
            }

        case "table":
            let rows = parseDOMTable(elem, fnIDToMarker: fnIDToMarker)
            if !rows.isEmpty {
                blocks.append(ContentBlock(kind: .table, text: "表格（\(rows.count) 行）", tableRows: rows, sourcePage: pageIndex))
            }

        case "ul", "ol":
            let isOrdered = (tag == "ol")
            var itemIdx = 0
            for child in (elem.children ?? []) {
                if let li = child as? XMLElement, localName(li) == "li" {
                    itemIdx += 1
                    let text = extractPlainText(from: li, fnIDToMarker: fnIDToMarker)
                    if !text.isEmpty {
                        let prefix = isOrdered ? "\(itemIdx). " : "• "
                        blocks.append(ContentBlock(kind: .paragraph, text: prefix + text, sourcePage: pageIndex))
                    }
                }
            }

        case "p":
            // Extract any inline images inside <p> first
            if let imgData = findAndLoadImage(in: elem, chapterDir: chapterDir) {
                blocks.append(ContentBlock(kind: .image, text: "", imageData: imgData, imageCaption: nil, sourcePage: pageIndex))
            }
            let text = extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
            if !text.isEmpty {
                let kind: BlockKind
                if cls.contains("caption") { kind = .caption }
                else if cls.contains("kaiti") || cls.contains("quote") { kind = .kaitiQuote }
                else { kind = .paragraph }
                blocks.append(ContentBlock(kind: kind, text: text, sourcePage: pageIndex))
            }

        case "div", "section", "article", "main", "body":
            if cls.contains("kaiti-letter") {
                let text = extractMultiParagraphText(from: elem, fnIDToMarker: fnIDToMarker)
                if !text.isEmpty {
                    blocks.append(ContentBlock(kind: .kaitiLetter, text: text, sourcePage: pageIndex))
                }
                return
            }
            if cls.contains("section-divider") {
                blocks.append(ContentBlock(kind: .divider, text: "", sourcePage: pageIndex))
                return
            }

            // If this container has block-level children, recursively walk all children (handles arbitrarily deep nested divs!)
            let hasBlockChildren = (elem.children ?? []).contains { child in
                guard let c = child as? XMLElement else { return false }
                let n = localName(c)
                return ["div", "section", "article", "p", "h1", "h2", "h3", "h4", "blockquote", "figure", "table", "ul", "ol", "hr", "svg", "img"].contains(n)
            }

            if hasBlockChildren {
                for child in (elem.children ?? []) {
                    if let childElem = child as? XMLElement {
                        walkDOMElement(
                            childElem,
                            chapterDir: chapterDir,
                            pageIndex: pageIndex,
                            fnIDToMarker: fnIDToMarker,
                            skipNodes: skipNodes,
                            blocks: &blocks,
                            firstHeading: &firstHeading
                        )
                    } else if child.kind == .text, let raw = child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        blocks.append(ContentBlock(kind: .paragraph, text: raw, sourcePage: pageIndex))
                    }
                }
            } else {
                // Leaf container holding direct text
                let text = extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
                if !text.isEmpty {
                    blocks.append(ContentBlock(kind: .paragraph, text: text, sourcePage: pageIndex))
                }
            }

        default:
            for child in (elem.children ?? []) {
                if let childElem = child as? XMLElement {
                    walkDOMElement(
                        childElem,
                        chapterDir: chapterDir,
                        pageIndex: pageIndex,
                        fnIDToMarker: fnIDToMarker,
                        skipNodes: skipNodes,
                        blocks: &blocks,
                        firstHeading: &firstHeading
                    )
                }
            }
        }
    }

    // MARK: - DOM Helper Methods

    private static func localName(_ elem: XMLElement) -> String {
        (elem.localName ?? elem.name ?? "").lowercased()
    }

    private static func findFirstElement(named target: String, in root: XMLElement?) -> XMLElement? {
        guard let root = root else { return nil }
        if localName(root) == target { return root }
        for child in (root.children ?? []) {
            if let elem = child as? XMLElement, let found = findFirstElement(named: target, in: elem) {
                return found
            }
        }
        return nil
    }

    private static func findAndLoadImage(in elem: XMLElement, chapterDir: URL) -> Data? {
        let tag = localName(elem)
        if tag == "img", let src = elem.attribute(forName: "src")?.stringValue {
            return loadImage(src: src, chapterDir: chapterDir)
        }
        if tag == "image" {
            let href = elem.attribute(forName: "xlink:href")?.stringValue
                ?? elem.attribute(forName: "href")?.stringValue
            if let src = href {
                return loadImage(src: src, chapterDir: chapterDir)
            }
        }
        for child in (elem.children ?? []) {
            if let c = child as? XMLElement, let data = findAndLoadImage(in: c, chapterDir: chapterDir) {
                return data
            }
        }
        return nil
    }

    private static func loadImage(src: String, chapterDir: URL) -> Data? {
        let decoded = src.removingPercentEncoding ?? src
        let url = chapterDir.appendingPathComponent(decoded).standardizedFileURL
        return try? Data(contentsOf: url)
    }

    private static func extractPlainText(from node: XMLNode, fnIDToMarker: [String: String]) -> String {
        var out = ""
        if node.kind == .text {
            out += node.stringValue ?? ""
        } else if let elem = node as? XMLElement {
            let tag = localName(elem)
            if tag == "br" {
                out += "\n"
            } else if tag == "a", let href = elem.attribute(forName: "href")?.stringValue, href.contains("#") {
                let targetID = String(href.split(separator: "#").last ?? "")
                if let mapped = fnIDToMarker[targetID] {
                    out += "[[fn:\(mapped)]]"
                    return out
                }
                let epubType = (elem.attribute(forName: "epub:type")?.stringValue ?? "").lowercased()
                let label = (elem.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]()（） "))
                if (epubType.contains("noteref") || (label.count <= 3 && label.allSatisfy(\.isNumber))) && !label.isEmpty {
                    out += "[[fn:\(label)]]"
                    return out
                }
                for child in (elem.children ?? []) {
                    out += extractPlainText(from: child, fnIDToMarker: fnIDToMarker)
                }
            } else {
                for child in (elem.children ?? []) {
                    out += extractPlainText(from: child, fnIDToMarker: fnIDToMarker)
                }
            }
        }
        return out
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractMultiParagraphText(from elem: XMLElement, fnIDToMarker: [String: String]) -> String {
        var lines: [String] = []
        for child in (elem.children ?? []) {
            if let c = child as? XMLElement, localName(c) == "p" || localName(c) == "div" {
                let t = extractPlainText(from: c, fnIDToMarker: fnIDToMarker)
                if !t.isEmpty { lines.append(t) }
            }
        }
        if lines.isEmpty {
            return extractPlainText(from: elem, fnIDToMarker: fnIDToMarker)
        }
        return lines.joined(separator: "\n")
    }

    private static func parseDOMTable(_ tableElem: XMLElement, fnIDToMarker: [String: String]) -> [[String]] {
        var rows: [[String]] = []
        func collectRows(in node: XMLElement) {
            for child in (node.children ?? []) {
                guard let elem = child as? XMLElement else { continue }
                let tag = localName(elem)
                if tag == "tr" {
                    var cols: [String] = []
                    for cellNode in (elem.children ?? []) {
                        if let cell = cellNode as? XMLElement, (localName(cell) == "th" || localName(cell) == "td") {
                            cols.append(extractPlainText(from: cell, fnIDToMarker: fnIDToMarker))
                        }
                    }
                    if !cols.isEmpty { rows.append(cols) }
                } else if tag == "thead" || tag == "tbody" || tag == "tfoot" {
                    collectRows(in: elem)
                }
            }
        }
        collectRows(in: tableElem)
        return rows
    }

    // MARK: - Unzip, OPF & TOC Metadata Helpers

    private static func runUnzip(epubURL: URL, to dir: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-qq", "-o", epubURL.path, "-d", dir.path]
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = pipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "unzip exit \(proc.terminationStatus)"
            throw ImportError.unzipFailed(errMsg)
        }
    }

    private static func locateOPF(in rootDir: URL) throws -> URL {
        let containerURL = rootDir.appendingPathComponent("META-INF/container.xml")
        if let xml = try? String(contentsOf: containerURL, encoding: .utf8),
           let fullPath = firstAttribute(in: xml, pattern: #"full-path\s*=\s*["']([^"']+)["']"#) {
            let candidate = rootDir.appendingPathComponent(fullPath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        if let enumerator = FileManager.default.enumerator(at: rootDir, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                if fileURL.pathExtension.lowercased() == "opf" {
                    return fileURL
                }
            }
        }
        throw ImportError.missingOPF
    }

    private struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    private static func parseManifest(_ opf: String) -> [String: ManifestItem] {
        var result: [String: ManifestItem] = [:]
        guard let regex = try? NSRegularExpression(pattern: #"<item\b([^>]+)/?>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return result
        }
        for m in regex.matches(in: opf, range: NSRange(opf.startIndex..., in: opf)) {
            guard let r = Range(m.range(at: 1), in: opf) else { continue }
            let attrs = String(opf[r])
            guard let id = firstAttribute(in: attrs, pattern: #"\bid\s*=\s*["']([^"']+)["']"#),
                  let rawHref = firstAttribute(in: attrs, pattern: #"\bhref\s*=\s*["']([^"']+)["']"#) else {
                continue
            }
            let href = rawHref.removingPercentEncoding ?? rawHref
            let mediaType = firstAttribute(in: attrs, pattern: #"\bmedia-type\s*=\s*["']([^"']+)["']"#) ?? ""
            let props = firstAttribute(in: attrs, pattern: #"\bproperties\s*=\s*["']([^"']+)["']"#) ?? ""
            result[id] = ManifestItem(id: id, href: href, mediaType: mediaType, properties: props)
        }
        return result
    }

    private static func parseSpineIDs(_ opf: String) -> [String] {
        var ids: [String] = []
        guard let regex = try? NSRegularExpression(pattern: #"<itemref\b[^>]*\bidref\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]) else {
            return ids
        }
        for m in regex.matches(in: opf, range: NSRange(opf.startIndex..., in: opf)) {
            if let r = Range(m.range(at: 1), in: opf) {
                ids.append(String(opf[r]))
            }
        }
        return ids
    }

    private static func findCoverItem(opfContent: String, manifest: [String: ManifestItem]) -> ManifestItem? {
        if let propCover = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            return propCover
        }
        if let metaCoverID = firstAttribute(in: opfContent, pattern: #"<meta\b[^>]*name\s*=\s*["']cover["'][^>]*content\s*=\s*["']([^"']+)["']"#),
           let item = manifest[metaCoverID] {
            return item
        }
        return manifest.values.first(where: { $0.mediaType.hasPrefix("image/") && $0.href.lowercased().contains("cover") })
    }

    private static func parseTOCTitleMap(opfDir: URL, manifest: [String: ManifestItem]) -> [String: (title: String, level: Int)] {
        var map: [String: (title: String, level: Int)] = [:]

        // Parse nested nav.xhtml via XMLDocument to preserve exact hierarchy level!
        if let navItem = manifest.values.first(where: { $0.properties.contains("nav") }),
           let navHTML = try? String(contentsOf: opfDir.appendingPathComponent(navItem.href), encoding: .utf8),
           let doc = try? XMLDocument(xmlString: navHTML, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
           let root = doc.rootElement() {
            func walkNav(_ elem: XMLElement, depth: Int) {
                let tag = localName(elem)
                let nextDepth = (tag == "ol" || tag == "ul") ? depth + 1 : depth
                if tag == "a", let rawHref = elem.attribute(forName: "href")?.stringValue {
                    let filePart = String(rawHref.split(separator: "#").first ?? "")
                    let href = normalizeHref(filePart)
                    let title = (elem.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "　 \n\t"))
                    if !href.isEmpty && !title.isEmpty && map[href] == nil {
                        map[href] = (title, max(1, min(3, depth)))
                    }
                }
                for child in (elem.children ?? []) {
                    if let c = child as? XMLElement {
                        walkNav(c, depth: nextDepth)
                    }
                }
            }
            walkNav(root, depth: 0)
        }

        // Fallback to toc.ncx
        if map.isEmpty,
           let ncxItem = manifest.values.first(where: { $0.mediaType.contains("ncx") || $0.href.lowercased().hasSuffix(".ncx") }),
           let ncxXML = try? String(contentsOf: opfDir.appendingPathComponent(ncxItem.href), encoding: .utf8),
           let doc = try? XMLDocument(xmlString: ncxXML, options: [.nodeLoadExternalEntitiesNever]),
           let root = doc.rootElement() {
            func walkNCX(_ elem: XMLElement, depth: Int) {
                let tag = localName(elem)
                let nextDepth = (tag == "navpoint") ? depth + 1 : depth
                if tag == "navpoint" {
                    let title = findFirstElement(named: "text", in: elem)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let src = findFirstElement(named: "content", in: elem)?.attribute(forName: "src")?.stringValue ?? ""
                    let filePart = String(src.split(separator: "#").first ?? "")
                    let href = normalizeHref(filePart)
                    if !href.isEmpty && !title.isEmpty && map[href] == nil {
                        map[href] = (title, max(1, min(3, nextDepth)))
                    }
                }
                for child in (elem.children ?? []) {
                    if let c = child as? XMLElement {
                        walkNCX(c, depth: nextDepth)
                    }
                }
            }
            walkNCX(root, depth: 0)
        }

        return map
    }

    private static func firstTagContent(in xml: String, tag: String) -> String? {
        let pattern = "<\(NSRegularExpression.escapedPattern(for: tag))\\b[^>]*>(.*?)</\(NSRegularExpression.escapedPattern(for: tag))>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let r = Range(m.range(at: 1), in: xml) else { return nil }
        return String(xml[r])
    }

    private static func firstAttribute(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func cleanInlineText(_ html: String) -> String {
        decodeHTMLEntities(
            html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        )
        .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func normalizeHref(_ href: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        return decoded.replacingOccurrences(of: "../", with: "").lowercased()
    }
}
