import Foundation
import AppKit

/// 标准 EPUB 3.0 + NCX (EPUB 2 兼容) 打包器
/// 严格遵循 Kindle Send to Kindle 与 Calibre 规范：
/// - mimetype 作为 ZIP 第一个未压缩条目（无额外字段）
/// - 完整的 content.opf（支持竖排 page-progression-direction="rtl"）
/// - 完整多级 nav.xhtml 与 toc.ncx
/// - 可选嵌入自定义楷体字体（ttf/otf）
/// - 自动优化插图尺寸以适配 Send to Kindle 体积要求
enum EPUBExporter {

    struct ExportResult {
        let outputURL: URL
        let fileSizeBytes: Int64
        let warnings: [String]
        let embeddedFontSummary: String?
    }

    enum ExportError: LocalizedError {
        case zipFailed(String)
        case noChapters

        var errorDescription: String? {
            switch self {
            case .zipFailed(let msg): return "打包 EPUB 失败：\(msg)"
            case .noChapters: return "当前书籍没有任何章节，无法导出。"
            }
        }
    }

    static func export(project: BookProject, to destinationURL: URL) throws -> ExportResult {
        guard !project.chapters.isEmpty else {
            throw ExportError.noChapters
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("MoYunEPUB_\(UUID().uuidString)")
        let metaInfDir = tempDir.appendingPathComponent("META-INF")
        let oebpsDir = tempDir.appendingPathComponent("OEBPS")
        let stylesDir = oebpsDir.appendingPathComponent("Styles")
        let textDir = oebpsDir.appendingPathComponent("Text")
        let imagesDir = oebpsDir.appendingPathComponent("Images")
        let fontsDir = oebpsDir.appendingPathComponent("Fonts")

        try fm.createDirectory(at: metaInfDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: stylesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: textDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        var warnings: [String] = []
        let conv = { (s: String) in ScriptConverter.convert(s, mode: project.settings.scriptConversion) }
        let bookTitle = conv(project.title.isEmpty ? "未命名书籍" : project.title)
        let bookAuthor = conv(project.author.isEmpty ? "佚名" : project.author)
        let bookPublisher = conv(project.publisher)
        let bookDesc = conv(project.bookDescription)
        let bookLang = project.language.isEmpty ? "zh-CN" : project.language
        let bookUUID = "urn:uuid:\(project.id.uuidString.lowercased())"

        // 1. mimetype (no trailing newline!)
        try "application/epub+zip".write(to: tempDir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)

        // 2. META-INF/container.xml
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        try containerXML.write(to: metaInfDir.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)

        // 2b. META-INF/com.apple.ibooks.display-options.xml (required for Apple Books to honor embedded fonts)
        let ibooksOptionsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <display_options>
          <platform name="*">
            <option name="specified-fonts">true</option>
          </platform>
        </display_options>
        """
        try ibooksOptionsXML.write(to: metaInfDir.appendingPathComponent("com.apple.ibooks.display-options.xml"), atomically: true, encoding: .utf8)

        // 3. Embedded Body Font + Kaiti Font + Locked English Times New Roman Font (with automatic smart subsetting)
        let isEnglishBook = bookLang.lowercased().hasPrefix("en")
        let charSets = FontEmbedManager.collectBookCharacterSets(project: project)
        var embeddedBodyFile: String? = nil
        var embeddedBodyMediaType: String? = nil
        var embeddedKaitiFile: String? = nil
        var embeddedKaitiMediaType: String? = nil
        var embeddedEnglishFile: String? = nil
        var embeddedEnglishMediaType: String? = nil
        var fontSummaryParts: [String] = []

        if isEnglishBook {
            if let resolvedEnglish = FontEmbedManager.resolveEnglishFont() {
                let outcome = try FontEmbedManager.prepareFontForEPUB(
                    resolved: resolvedEnglish,
                    baseName: "MoYunEnglish",
                    usedText: charSets.bodyText,
                    shouldSubset: project.settings.subsetEmbeddedFonts,
                    fontsDir: fontsDir,
                    tempDir: tempDir
                )
                embeddedEnglishFile = outcome.fileName
                embeddedEnglishMediaType = outcome.mediaType
                if let w = outcome.warning { warnings.append(w) }
                let sizeStr = ByteCountFormatter.string(fromByteCount: outcome.finalBytes, countStyle: .file)
                fontSummaryParts.append("\(resolvedEnglish.displayName) \(sizeStr)")
            } else {
                warnings.append("未找到 Times New Roman 字体文件，已使用系统 Times New Roman 锁定字体栈。")
            }
        } else {
            if project.settings.embedBodyFont {
                if let resolvedBody = FontEmbedManager.resolveBodyFont(settings: project.settings) {
                    let outcome = try FontEmbedManager.prepareFontForEPUB(
                        resolved: resolvedBody,
                        baseName: "MoYunBody",
                        usedText: charSets.bodyText,
                        shouldSubset: project.settings.subsetEmbeddedFonts,
                        fontsDir: fontsDir,
                        tempDir: tempDir
                    )
                    embeddedBodyFile = outcome.fileName
                    embeddedBodyMediaType = outcome.mediaType
                    if let w = outcome.warning { warnings.append(w) }
                    let sizeStr = ByteCountFormatter.string(fromByteCount: outcome.finalBytes, countStyle: .file)
                    fontSummaryParts.append("\(resolvedBody.displayName) \(sizeStr)")
                } else {
                    warnings.append("未找到内置或自定义正文字体，已回退为阅读器默认正文字体。")
                }
            }

            let needsVerticalKaitiNotes = (project.settings.writingMode == .verticalRTL) && charSets.bodyText.contains("（")
            if project.settings.embedKaitiFont && (charSets.hasKaitiBlocks || needsVerticalKaitiNotes) {
                if let resolvedKaiti = FontEmbedManager.resolveKaitiFont(settings: project.settings) {
                    let kaitiSubsetText = needsVerticalKaitiNotes ? charSets.bodyText : charSets.kaitiText
                    let outcome = try FontEmbedManager.prepareFontForEPUB(
                        resolved: resolvedKaiti,
                        baseName: "MoYunKaiti",
                        usedText: kaitiSubsetText,
                        shouldSubset: project.settings.subsetEmbeddedFonts,
                        fontsDir: fontsDir,
                        tempDir: tempDir
                    )
                    embeddedKaitiFile = outcome.fileName
                    embeddedKaitiMediaType = outcome.mediaType
                    if let w = outcome.warning { warnings.append(w) }
                    let sizeStr = ByteCountFormatter.string(fromByteCount: outcome.finalBytes, countStyle: .file)
                    let lockTag = project.settings.lockKaitiFont ? "已锁定" : "可切换"
                    fontSummaryParts.append("\(resolvedKaiti.displayName) \(sizeStr)（\(lockTag)）")
                } else {
                    warnings.append("未找到内置或自定义楷体字体，已自动回退为系统楷体栈。")
                }
            }
        }

        // 4. Styles/book.css
        let css = EPUBRenderer.generateCSS(
            settings: project.settings,
            language: bookLang,
            forPreview: false,
            embeddedBodyFontFilename: embeddedBodyFile,
            embeddedKaitiFontFilename: embeddedKaitiFile,
            embeddedEnglishFontFilename: embeddedEnglishFile
        )
        try css.write(to: stylesDir.appendingPathComponent("book.css"), atomically: true, encoding: .utf8)

        // 5. Manifest & Spine collectors
        var manifestItems: [(id: String, href: String, mediaType: String, properties: String?)] = [
            ("nav", "nav.xhtml", "application/xhtml+xml", "nav"),
            ("ncx", "toc.ncx", "application/x-dtbncx+xml", nil),
            ("css", "Styles/book.css", "text/css", nil)
        ]
        var spineItemIDs: [String] = []

        if let engFile = embeddedEnglishFile, let engType = embeddedEnglishMediaType {
            manifestItems.append(("font_english", "Fonts/\(engFile)", engType, nil))
        }
        if let bodyFile = embeddedBodyFile, let bodyType = embeddedBodyMediaType {
            manifestItems.append(("font_body", "Fonts/\(bodyFile)", bodyType, nil))
        }
        if let kaitiFile = embeddedKaitiFile, let kaitiType = embeddedKaitiMediaType {
            manifestItems.append(("font_kaiti", "Fonts/\(kaitiFile)", kaitiType, nil))
        }

        // 6. Cover Image & Cover Page
        var hasCover = false
        if let rawCover = project.coverImageData {
            let coverData = optimizeImageIfNeeded(rawCover, maxWidth: 1200, quality: 0.84) ?? rawCover
            try coverData.write(to: imagesDir.appendingPathComponent("cover.jpg"))
            manifestItems.append(("cover-image", "Images/cover.jpg", "image/jpeg", "cover-image"))
            let coverXHTML = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="\(bookLang)" lang="\(bookLang)">
            <head>
                <meta charset="utf-8"/>
                <title>封面</title>
                <style>
                    html, body { margin: 0; padding: 0; height: 100%; text-align: center; }
                    img { max-width: 100%; max-height: 100%; object-fit: contain; }
                </style>
            </head>
            <body>
                <img src="../Images/cover.jpg" alt="\(EPUBRenderer.escapeXML(bookTitle))"/>
            </body>
            </html>
            """
            try coverXHTML.write(to: textDir.appendingPathComponent("cover.xhtml"), atomically: true, encoding: .utf8)
            manifestItems.append(("cover-page", "Text/cover.xhtml", "application/xhtml+xml", nil))
            spineItemIDs.append("cover-page")
            hasCover = true
        }

        // 7. Title Page
        let titlePageXHTML = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="\(bookLang)" lang="\(bookLang)">
        <head>
            <meta charset="utf-8"/>
            <title>\(EPUBRenderer.escapeXML(bookTitle))</title>
            <link rel="stylesheet" type="text/css" href="../Styles/book.css"/>
        </head>
        <body>
            <div style="text-align:center; margin-top: 22%; padding: 0 8%;">
                <h1 style="font-size: 1.8em; border: none; text-align: center; margin-bottom: 0.6em;">\(EPUBRenderer.escapeXML(bookTitle))</h1>
                <p style="text-indent: 0; text-align: center; font-size: 1.05em; opacity: 0.85;">\(EPUBRenderer.escapeXML(bookAuthor))</p>
                \(bookPublisher.isEmpty ? "" : "<p style=\"text-indent: 0; text-align: center; font-size: 0.9em; opacity: 0.65; margin-top: 1.5em;\">\(EPUBRenderer.escapeXML(bookPublisher))</p>")
                \(bookDesc.isEmpty ? "" : "<p style=\"text-indent: 2em; text-align: left; font-size: 0.9em; opacity: 0.8; margin-top: 2em; line-height: 1.65;\">\(EPUBRenderer.escapeXML(bookDesc))</p>")
            </div>
        </body>
        </html>
        """
        try titlePageXHTML.write(to: textDir.appendingPathComponent("titlepage.xhtml"), atomically: true, encoding: .utf8)
        manifestItems.append(("titlepage", "Text/titlepage.xhtml", "application/xhtml+xml", nil))
        spineItemIDs.append("titlepage")

        // 8. Chapters & Embedded Images
        var imageCounter = 0
        var chapterEntries: [(id: String, href: String, title: String, level: Int)] = []

        for (index, chapter) in project.chapters.enumerated() {
            let numStr = String(format: "%03d", index + 1)
            let chID = "ch_\(numStr)"
            let chHref = "Text/\(chID).xhtml"
            let chTitle = conv(chapter.title.isEmpty ? "第 \(index + 1) 章" : chapter.title)

            // Save block images for this chapter
            var blockImageHrefMap: [UUID: String] = [:]
            for block in chapter.blocks where block.kind == .image {
                guard let rawImg = block.imageData else { continue }
                imageCounter += 1
                let imgName = String(format: "img_%04d.jpg", imageCounter)
                let finalData: Data
                if project.settings.compressImagesForSendToKindle {
                    finalData = optimizeImageIfNeeded(rawImg, maxWidth: project.settings.maxImageWidth, quality: 0.80) ?? rawImg
                } else {
                    finalData = rawImg
                }
                try finalData.write(to: imagesDir.appendingPathComponent(imgName))
                manifestItems.append(("img_\(imageCounter)", "Images/\(imgName)", "image/jpeg", nil))
                blockImageHrefMap[block.id] = "../Images/\(imgName)"
            }

            let xhtml = EPUBRenderer.renderChapterXHTML(
                chapter: chapter,
                chapterIndex: index + 1,
                language: bookLang,
                settings: project.settings,
                imageSrcResolver: { blockImageHrefMap[$0.id] },
                forPreview: false,
                embeddedBodyFontFilename: embeddedBodyFile,
                embeddedKaitiFontFilename: embeddedKaitiFile,
                embeddedEnglishFontFilename: embeddedEnglishFile
            )
            try xhtml.write(to: textDir.appendingPathComponent("\(chID).xhtml"), atomically: true, encoding: .utf8)

            manifestItems.append((chID, chHref, "application/xhtml+xml", nil))
            spineItemIDs.append(chID)
            chapterEntries.append((chID, chHref, chTitle, chapter.level))
        }

        // 9. OEBPS/nav.xhtml (EPUB 3 Navigation)
        let navHTML = buildNavXHTML(title: bookTitle, lang: bookLang, entries: chapterEntries)
        try navHTML.write(to: oebpsDir.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)

        // 10. OEBPS/toc.ncx (EPUB 2 Fallback for Kindle/Calibre)
        let ncxXML = buildTocNCX(uuid: bookUUID, title: bookTitle, entries: chapterEntries)
        try ncxXML.write(to: oebpsDir.appendingPathComponent("toc.ncx"), atomically: true, encoding: .utf8)

        // 11. OEBPS/content.opf
        let opfXML = buildContentOPF(
            uuid: bookUUID,
            title: bookTitle,
            author: bookAuthor,
            publisher: bookPublisher,
            description: bookDesc,
            lang: bookLang,
            hasCover: hasCover,
            isVerticalRTL: project.settings.writingMode == .verticalRTL,
            manifestItems: manifestItems,
            spineItemIDs: spineItemIDs
        )
        try opfXML.write(to: oebpsDir.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)

        // 12. Zip into .epub (mimetype stored uncompressed first, then META-INF and OEBPS compressed)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }

        try runZip(args: ["-X0", destinationURL.path, "mimetype"], cwd: tempDir)
        try runZip(args: ["-rX9", destinationURL.path, "META-INF", "OEBPS"], cwd: tempDir)

        let attrs = try fm.attributesOfItem(atPath: destinationURL.path)
        let sizeBytes = (attrs[.size] as? Int64) ?? 0

        if sizeBytes > 50 * 1024 * 1024 {
            warnings.append("文件体积为 \(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file))，超过邮件 Send to Kindle 的 50MB 限制，建议使用 Send to Kindle 网页版（支持 200MB）或 USB/Calibre 传输。")
        }

        let fontSummary = fontSummaryParts.isEmpty ? nil : fontSummaryParts.joined(separator: " + ")
        return ExportResult(outputURL: destinationURL, fileSizeBytes: sizeBytes, warnings: warnings, embeddedFontSummary: fontSummary)
    }

    // MARK: - OPF / NAV / NCX Builders

    private static func buildContentOPF(
        uuid: String,
        title: String,
        author: String,
        publisher: String,
        description: String,
        lang: String,
        hasCover: Bool,
        isVerticalRTL: Bool,
        manifestItems: [(id: String, href: String, mediaType: String, properties: String?)],
        spineItemIDs: [String]
    ) -> String {
        let isoDate = ISO8601DateFormatter().string(from: Date())
        let directionAttr = isVerticalRTL ? " page-progression-direction=\"rtl\"" : ""

        let manifestXML = manifestItems.map { item in
            let propAttr = item.properties.map { " properties=\"\($0)\"" } ?? ""
            return "    <item id=\"\(item.id)\" href=\"\(item.href)\" media-type=\"\(item.mediaType)\"\(propAttr)/>"
        }.joined(separator: "\n")

        let spineXML = spineItemIDs.map { id in
            "    <itemref idref=\"\(id)\"/>"
        }.joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId" xml:lang="\(lang)">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="BookId">\(uuid)</dc:identifier>
            <dc:title>\(EPUBRenderer.escapeXML(title))</dc:title>
            <dc:creator>\(EPUBRenderer.escapeXML(author))</dc:creator>
            <dc:language>\(lang)</dc:language>
            \(publisher.isEmpty ? "" : "<dc:publisher>\(EPUBRenderer.escapeXML(publisher))</dc:publisher>")
            \(description.isEmpty ? "" : "<dc:description>\(EPUBRenderer.escapeXML(description))</dc:description>")
            <meta property="dcterms:modified">\(isoDate)</meta>
            \(isVerticalRTL ? "<meta name=\"primary-writing-mode\" content=\"vertical-rl\"/>" : "")
            \(hasCover ? "<meta name=\"cover\" content=\"cover-image\"/>" : "")
          </metadata>
          <manifest>
        \(manifestXML)
          </manifest>
          <spine toc="ncx"\(directionAttr)>
        \(spineXML)
          </spine>
        </package>
        """
    }

    private final class TOCNode {
        let title: String
        let href: String
        let level: Int
        var children: [TOCNode] = []
        init(title: String, href: String, level: Int) {
            self.title = title
            self.href = href
            self.level = level
        }
    }

    private static func buildTOCTree(from entries: [(id: String, href: String, title: String, level: Int)]) -> [TOCNode] {
        var roots: [TOCNode] = []
        var stack: [TOCNode] = []
        for e in entries {
            let lvl = max(1, min(3, e.level))
            let node = TOCNode(title: e.title, href: e.href, level: lvl)
            while let last = stack.last, last.level >= lvl {
                stack.removeLast()
            }
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            stack.append(node)
        }
        return roots
    }

    private static func renderNavNodes(_ nodes: [TOCNode], indent: String) -> String {
        nodes.map { node in
            let titleEsc = EPUBRenderer.escapeXML(node.title)
            if node.children.isEmpty {
                return "\(indent)<li><a href=\"\(node.href)\">\(titleEsc)</a></li>"
            } else {
                let childHTML = renderNavNodes(node.children, indent: indent + "    ")
                return """
                \(indent)<li><a href="\(node.href)">\(titleEsc)</a>
                \(indent)  <ol>
                \(childHTML)
                \(indent)  </ol>
                \(indent)</li>
                """
            }
        }.joined(separator: "\n")
    }

    private static func buildNavXHTML(
        title: String,
        lang: String,
        entries: [(id: String, href: String, title: String, level: Int)]
    ) -> String {
        let tree = buildTOCTree(from: entries)
        let items = renderNavNodes(tree, indent: "        ")
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(lang)" lang="\(lang)">
        <head>
            <meta charset="utf-8"/>
            <title>目录</title>
            <link rel="stylesheet" type="text/css" href="Styles/book.css"/>
        </head>
        <body>
            <nav epub:type="toc" id="toc">
                <h1>目录</h1>
                <ol>
        \(items)
                </ol>
            </nav>
        </body>
        </html>
        """
    }

    private static func buildTocNCX(
        uuid: String,
        title: String,
        entries: [(id: String, href: String, title: String, level: Int)]
    ) -> String {
        let tree = buildTOCTree(from: entries)
        var playOrder = 0
        let maxDepth = entries.map(\.level).max() ?? 1

        func renderNCXNodes(_ nodes: [TOCNode], indent: String) -> String {
            nodes.map { node in
                playOrder += 1
                let order = playOrder
                let titleEsc = EPUBRenderer.escapeXML(node.title)
                let childXML = node.children.isEmpty ? "" : "\n" + renderNCXNodes(node.children, indent: indent + "  ")
                return """
                \(indent)<navPoint id="navPoint-\(order)" playOrder="\(order)">
                \(indent)  <navLabel><text>\(titleEsc)</text></navLabel>
                \(indent)  <content src="\(node.href)"/>\(childXML)
                \(indent)</navPoint>
                """
            }.joined(separator: "\n")
        }

        let navPoints = renderNCXNodes(tree, indent: "    ")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head>
            <meta name="dtb:uid" content="\(uuid)"/>
            <meta name="dtb:depth" content="\(max(1, min(3, maxDepth)))"/>
            <meta name="dtb:totalPageCount" content="0"/>
            <meta name="dtb:maxPageNumber" content="0"/>
          </head>
          <docTitle><text>\(EPUBRenderer.escapeXML(title))</text></docTitle>
          <navMap>
        \(navPoints)
          </navMap>
        </ncx>
        """
    }

    // MARK: - Helpers

    private static func optimizeImageIfNeeded(_ data: Data, maxWidth: Int, quality: CGFloat) -> Data? {
        guard let nsImage = NSImage(data: data),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return PDFExtractionEngine.encodeJPEG(cgImage: cgImage, maxWidth: maxWidth, quality: quality)
    }

    private static func runZip(args: [String], cwd: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = pipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "zip exit code \(proc.terminationStatus)"
            throw ExportError.zipFailed(errMsg)
        }
    }
}
