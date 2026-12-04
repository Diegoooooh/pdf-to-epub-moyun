import Foundation

/// 已有旧 EPUB 批量字体修复与 Kindle KFX 楷体兼容升级引擎
/// - 保留原书籍全部正文、目录、插图、封面与脚注
/// - 重新按全书实际用字智能裁剪并注入「Kindle KFX 兼容（纯 ASCII PostScript 名 + fsType=0）」的正文与楷体双字体
/// - 自动修正旧版 CSS 中会被 Kindle 丢弃的 `!important` 与 `serif` 回退，改为 `cursive` 楷体映射 + WebKit `@supports` 锁楷体
/// - 自动补齐 Apple Books `specified-fonts` 配置，输出为 `原文件名_精排字体.epub`（绝不覆盖原文件）
enum EPUBFontRepairEngine {

    struct SingleRepairResult {
        let sourceURL: URL
        let outputURL: URL
        let fileSizeBytes: Int64
        let fontSummary: String
    }

    struct BatchRepairSummary {
        let succeeded: [SingleRepairResult]
        let failed: [(url: URL, reason: String)]
    }

    enum RepairError: LocalizedError {
        case unzipFailed(String)
        case zipFailed(String)
        case opfNotFound

        var errorDescription: String? {
            switch self {
            case .unzipFailed(let msg): return "解压旧 EPUB 失败：\(msg)"
            case .zipFailed(let msg): return "重新打包 EPUB 失败：\(msg)"
            case .opfNotFound: return "未在 EPUB 中找到有效的 content.opf 目录清单。"
            }
        }
    }

    static func repairBatch(urls: [URL], settings: TypesettingSettings) -> BatchRepairSummary {
        var succeeded: [SingleRepairResult] = []
        var failed: [(URL, String)] = []
        for url in urls {
            do {
                let res = try repairSingleEPUB(at: url, settings: settings)
                succeeded.append(res)
            } catch {
                failed.append((url, error.localizedDescription))
            }
        }
        return BatchRepairSummary(succeeded: succeeded, failed: failed)
    }

    static func repairSingleEPUB(at sourceURL: URL, settings: TypesettingSettings) throws -> SingleRepairResult {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("MoYunRepair_\(UUID().uuidString)")
        let workDir = tempDir.appendingPathComponent("book")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // 1. Unzip source EPUB
        try runProcess(executable: "/usr/bin/unzip", args: ["-q", sourceURL.path, "-d", workDir.path], cwd: tempDir, isZip: false)

        // 2. Locate OPF via META-INF/container.xml
        let opfURL = try locateOPF(in: workDir)
        let opfDir = opfURL.deletingLastPathComponent()
        let fontsDir = opfDir.appendingPathComponent("Fonts")
        let stylesDir = opfDir.appendingPathComponent("Styles")
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: stylesDir, withIntermediateDirectories: true)

        // 3. Ensure META-INF/com.apple.ibooks.display-options.xml exists
        let metaInfDir = workDir.appendingPathComponent("META-INF")
        try fm.createDirectory(at: metaInfDir, withIntermediateDirectories: true)
        let ibooksXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <display_options>
          <platform name="*">
            <option name="specified-fonts">true</option>
          </platform>
        </display_options>
        """
        try ibooksXML.write(to: metaInfDir.appendingPathComponent("com.apple.ibooks.display-options.xml"), atomically: true, encoding: .utf8)

        // 4. Scan all XHTML/HTML files to collect character sets & normalize old Kaiti inline styles
        let xhtmlFiles = findFiles(in: opfDir, extensions: ["xhtml", "html", "htm"])
        let baseChars = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"
            + "，。、；：？！“”‘’「」『』（）《》〈〉【】〔〕——……·～　·－—–•◦❖*[]（）"
            + "目录封面注释第章节卷篇附录参考文献后记序言前言引论导论结语"
        var bodySet = Set<Character>(baseChars)
        var kaitiSet = Set<Character>(baseChars)
        var hasKaitiBlocks = false

        let kaitiTagRx = try? NSRegularExpression(
            pattern: #"<(blockquote|div|p)\b[^>]*class=["'][^"']*(?:kaiti-quote|kaiti-letter|kaiti)[^"']*["'][^>]*>([\s\S]*?)</\1>"#,
            options: [.caseInsensitive]
        )
        let genericBlockquoteRx = try? NSRegularExpression(
            pattern: #"<blockquote\b[^>]*>([\s\S]*?)</blockquote>"#,
            options: [.caseInsensitive]
        )
        let oldImportantInlineRx = try? NSRegularExpression(
            pattern: #"style="font-family:[^"]*MoYun(?:Custom)?Kaiti[^"]*!important;?""#,
            options: [.caseInsensitive]
        )

        for fileURL in xhtmlFiles {
            guard var html = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let plainAll = stripHTMLTags(html)
            for ch in plainAll { bodySet.insert(ch) }

            let ns = html as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let rx = kaitiTagRx {
                for m in rx.matches(in: html, range: fullRange) {
                    hasKaitiBlocks = true
                    let inner = stripHTMLTags(ns.substring(with: m.range(at: 2)))
                    for ch in inner { kaitiSet.insert(ch) }
                }
            }
            if let rx = genericBlockquoteRx {
                for m in rx.matches(in: html, range: fullRange) {
                    hasKaitiBlocks = true
                    let inner = stripHTMLTags(ns.substring(with: m.range(at: 1)))
                    for ch in inner { kaitiSet.insert(ch) }
                }
            }

            // Upgrade old broken `!important` inline Kaiti styles to Kindle-KFX-safe inline styles
            var modified = false
            if let rx = oldImportantInlineRx, rx.firstMatch(in: html, range: fullRange) != nil {
                html = rx.stringByReplacingMatches(
                    in: html,
                    range: fullRange,
                    withTemplate: "style=\"font-family: 'MoYunKaiti', 'STKai', 'KaiTi', cursive;\""
                )
                modified = true
            }
            // Also inject Kindle-safe inline font-family on bare kaiti-quote / kaiti-letter tags that lack style="..."
            if html.contains("class=\"kaiti-quote\"") && !html.contains("class=\"kaiti-quote\" style=") {
                html = html.replacingOccurrences(
                    of: "class=\"kaiti-quote\">",
                    with: "class=\"kaiti-quote\" style=\"font-family: 'MoYunKaiti', 'STKai', 'KaiTi', cursive;\">"
                )
                modified = true
            }
            if html.contains("class=\"kaiti-letter\"") && !html.contains("class=\"kaiti-letter\" style=") {
                html = html.replacingOccurrences(
                    of: "class=\"kaiti-letter\">",
                    with: "class=\"kaiti-letter\" style=\"font-family: 'MoYunKaiti', 'STKai', 'KaiTi', cursive;\">"
                )
                modified = true
            }
            if modified {
                try html.write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }

        // 5. Remove stale previously embedded MoYun/CustomKaiti font files
        if let existingFonts = try? fm.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil) {
            for f in existingFonts {
                let n = f.lastPathComponent.lowercased()
                if n.hasPrefix("moyunbody.") || n.hasPrefix("moyunkaiti.") || n.hasPrefix("customkaiti.") {
                    try? fm.removeItem(at: f)
                }
            }
        }

        // 6. Prepare fresh Kindle-KFX-sanitized Body + Kaiti subset fonts
        var bodyOutcome: FontEmbedManager.SubsetOutcome? = nil
        var kaitiOutcome: FontEmbedManager.SubsetOutcome? = nil
        var summaryParts: [String] = []

        if let resolvedBody = FontEmbedManager.resolveBodyFont(settings: settings) {
            let out = try FontEmbedManager.prepareFontForEPUB(
                resolved: resolvedBody,
                baseName: "MoYunBody",
                usedText: String(bodySet),
                shouldSubset: settings.subsetEmbeddedFonts,
                fontsDir: fontsDir,
                tempDir: tempDir
            )
            bodyOutcome = out
            summaryParts.append("\(resolvedBody.displayName) \(ByteCountFormatter.string(fromByteCount: out.finalBytes, countStyle: .file))")
        }

        if hasKaitiBlocks, let resolvedKaiti = FontEmbedManager.resolveKaitiFont(settings: settings) {
            let out = try FontEmbedManager.prepareFontForEPUB(
                resolved: resolvedKaiti,
                baseName: "MoYunKaiti",
                usedText: String(kaitiSet),
                shouldSubset: settings.subsetEmbeddedFonts,
                fontsDir: fontsDir,
                tempDir: tempDir
            )
            kaitiOutcome = out
            summaryParts.append("\(resolvedKaiti.displayName) \(ByteCountFormatter.string(fromByteCount: out.finalBytes, countStyle: .file))")
        }

        // 7. Patch CSS stylesheet(s) with Kindle-KFX-safe @font-face + cursive Kaiti + WebKit @supports lock
        let cssFiles = findFiles(in: opfDir, extensions: ["css"])
        let repairCSSBlock = buildRepairCSS(bodyFile: bodyOutcome?.fileName, kaitiFile: kaitiOutcome?.fileName)
        if !cssFiles.isEmpty {
            for cssURL in cssFiles {
                guard var css = try? String(contentsOf: cssURL, encoding: .utf8) else { continue }
                // Strip previous MoYun repair block if re-run
                if let range = css.range(of: "/* === MOYUN_KINDLE_FONT_FIX_START === */") {
                    css = String(css[..<range.lowerBound])
                }
                // Remove old broken `@font-face` for MoYunCustomKaiti / MoYunBody / MoYunKaiti to avoid duplicates
                css = stripOldMoYunFontFaces(css)
                // Remove `!important` on old kaiti-quote/kaiti-letter rules so Kindle KFX never discards them
                css = css.replacingOccurrences(of: "serif !important;", with: "cursive;")
                css = css.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + repairCSSBlock + "\n"
                try css.write(to: cssURL, atomically: true, encoding: .utf8)
            }
        } else {
            let newCSSURL = stylesDir.appendingPathComponent("book.css")
            try repairCSSBlock.write(to: newCSSURL, atomically: true, encoding: .utf8)
        }

        // 8. Update content.opf manifest cleanly
        try updateOPFManifest(
            opfURL: opfURL,
            bodyOutcome: bodyOutcome,
            kaitiOutcome: kaitiOutcome
        )

        // 9. Ensure mimetype file exists with exact content
        try "application/epub+zip".write(to: workDir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)

        // 10. Save as `<original>_精排字体.epub` in the same folder (never overwrite original!)
        let baseStem = sourceURL.deletingPathExtension().lastPathComponent
        let cleanStem = baseStem.hasSuffix("_精排字体") ? baseStem : "\(baseStem)_精排字体"
        var destURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(cleanStem).epub")
        var counter = 2
        while fm.fileExists(atPath: destURL.path) {
            destURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(cleanStem)_\(counter).epub")
            counter += 1
        }

        try runProcess(executable: "/usr/bin/zip", args: ["-X0", destURL.path, "mimetype"], cwd: workDir, isZip: true)
        let topEntries = try fm.contentsOfDirectory(atPath: workDir.path).filter { $0 != "mimetype" && !$0.hasPrefix(".") }
        if !topEntries.isEmpty {
            try runProcess(executable: "/usr/bin/zip", args: ["-rX9", destURL.path] + topEntries, cwd: workDir, isZip: true)
        }

        let sizeBytes = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
        return SingleRepairResult(
            sourceURL: sourceURL,
            outputURL: destURL,
            fileSizeBytes: sizeBytes,
            fontSummary: summaryParts.joined(separator: " + ")
        )
    }

    // MARK: - Helpers

    private static func buildRepairCSS(bodyFile: String?, kaitiFile: String?) -> String {
        var rules: [String] = ["/* === MOYUN_KINDLE_FONT_FIX_START === */"]
        if let bf = bodyFile {
            let fmt = FontEmbedManager.cssFormat(forFilename: bf)
            rules.append("""
            @font-face {
                font-family: "MoYunBody";
                src: url("../Fonts/\(bf)") format("\(fmt)");
                font-weight: normal;
                font-style: normal;
            }
            body {
                font-family: "MoYunBody", "Source Han Serif SC", "Songti SC", "STSong", serif;
            }
            """)
        }
        if let kf = kaitiFile {
            let fmt = FontEmbedManager.cssFormat(forFilename: kf)
            rules.append("""
            @font-face {
                font-family: "MoYunKaiti";
                src: url("../Fonts/\(kf)") format("\(fmt)");
                font-weight: normal;
                font-style: normal;
            }
            blockquote,
            blockquote p,
            blockquote.kaiti-quote,
            blockquote.kaiti-quote p,
            blockquote.kaiti-quote span,
            div.kaiti-letter,
            div.kaiti-letter p,
            div.kaiti-letter span {
                font-family: "MoYunKaiti", "STKai", "KaiTi", "STKaiti", "Kaiti SC", cursive;
            }
            @supports (-webkit-appearance: none) {
                blockquote.kaiti-quote,
                blockquote.kaiti-quote p,
                blockquote.kaiti-quote span,
                div.kaiti-letter,
                div.kaiti-letter p,
                div.kaiti-letter span {
                    font-family: "MoYunKaiti", "STKai", "KaiTi", "STKaiti", "Kaiti SC", cursive !important;
                }
            }
            """)
        }
        rules.append("/* === MOYUN_KINDLE_FONT_FIX_END === */")
        return rules.joined(separator: "\n")
    }

    private static func stripOldMoYunFontFaces(_ css: String) -> String {
        guard let rx = try? NSRegularExpression(
            pattern: #"@font-face\s*\{[^}]*MoYun(?:Body|Kaiti|CustomKaiti)[^}]*\}"#,
            options: [.caseInsensitive]
        ) else { return css }
        let range = NSRange(css.startIndex..., in: css)
        return rx.stringByReplacingMatches(in: css, range: range, withTemplate: "")
    }

    private static func updateOPFManifest(
        opfURL: URL,
        bodyOutcome: FontEmbedManager.SubsetOutcome?,
        kaitiOutcome: FontEmbedManager.SubsetOutcome?
    ) throws {
        var opf = try String(contentsOf: opfURL, encoding: .utf8)

        // Remove stale manifest items for font_body / font_kaiti / CustomKaiti / MoYunBody / MoYunKaiti
        if let rx = try? NSRegularExpression(
            pattern: #"[ \t]*<item\b[^>]*(?:id=["'](?:font_body|font_kaiti)["']|href=["'][^"']*(?:MoYunBody|MoYunKaiti|CustomKaiti)[^"']*["'])[^>]*/?>\r?\n?"#,
            options: [.caseInsensitive]
        ) {
            opf = rx.stringByReplacingMatches(in: opf, range: NSRange(opf.startIndex..., in: opf), withTemplate: "")
        }

        var inserts: [String] = []
        if let b = bodyOutcome {
            inserts.append("    <item id=\"font_body\" href=\"Fonts/\(b.fileName)\" media-type=\"\(b.mediaType)\"/>")
        }
        if let k = kaitiOutcome {
            inserts.append("    <item id=\"font_kaiti\" href=\"Fonts/\(k.fileName)\" media-type=\"\(k.mediaType)\"/>")
        }
        if !inserts.isEmpty, let closeRange = opf.range(of: "</manifest>", options: .caseInsensitive) {
            opf.insert(contentsOf: inserts.joined(separator: "\n") + "\n  ", at: closeRange.lowerBound)
        }
        try opf.write(to: opfURL, atomically: true, encoding: .utf8)
    }

    private static func locateOPF(in workDir: URL) throws -> URL {
        let containerURL = workDir.appendingPathComponent("META-INF/container.xml")
        if let xml = try? String(contentsOf: containerURL, encoding: .utf8),
           let rx = try? NSRegularExpression(pattern: #"full-path=["']([^"']+)["']"#),
           let m = rx.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
           let r = Range(m.range(at: 1), in: xml) {
            let relPath = String(xml[r])
            let candidate = workDir.appendingPathComponent(relPath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let opfs = findFiles(in: workDir, extensions: ["opf"])
        if let first = opfs.first { return first }
        throw RepairError.opfNotFound
    }

    private static func findFiles(in dir: URL, extensions: [String]) -> [URL] {
        let exts = Set(extensions.map { $0.lowercased() })
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for case let url as URL in en {
            if exts.contains(url.pathExtension.lowercased()) {
                out.append(url)
            }
        }
        return out
    }

    private static func stripHTMLTags(_ html: String) -> String {
        html
            .replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    private static func runProcess(executable: String, args: [String], cwd: URL, isZip: Bool) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw isZip ? RepairError.zipFailed(msg) : RepairError.unzipFailed(msg)
        }
    }
}
