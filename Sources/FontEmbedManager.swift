import Foundation

/// 内置开源出版级字体定位与智能子集裁剪（fontTools.subset）引擎
/// - 内置正文字体：思源宋体（SourceHanSerifSC-Regular.otf，SIL OFL）
/// - 内置楷体字体：霞鹜文楷（LXGWWenKai-Regular.ttf，SIL OFL）
/// - 导出时按本书实际出现的字符自动裁剪子集，EPUB 仅增加约 1–3 MB，完美适配微信读书 / Apple Books / Kindle
enum FontEmbedManager {

    struct ResolvedFont {
        let url: URL
        let displayName: String
        let isCustom: Bool
        let fileExtension: String
        let mediaType: String
        let cssFormat: String
    }

    struct SubsetOutcome {
        let outputURL: URL
        let fileName: String
        let mediaType: String
        let cssFormat: String
        let didSubset: Bool
        let originalBytes: Int64
        let finalBytes: Int64
        let warning: String?
    }

    // MARK: - Locate Bundled Resources

    static var bundledFontsDirectory: URL? {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
           FileManager.default.fileExists(atPath: res.path) {
            return res
        }
        let cwdFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Fonts")
        if FileManager.default.fileExists(atPath: cwdFallback.path) {
            return cwdFallback
        }
        return nil
    }

    static var bundledPyLibsDirectory: URL? {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("PyLibs"),
           FileManager.default.fileExists(atPath: res.path) {
            return res
        }
        let cwdFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/PyLibs")
        if FileManager.default.fileExists(atPath: cwdFallback.path) {
            return cwdFallback
        }
        return nil
    }

    static var builtInBodyFontURL: URL? {
        guard let dir = bundledFontsDirectory else { return nil }
        let url = dir.appendingPathComponent("SourceHanSerifSC-Regular.otf")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var builtInKaitiFontURL: URL? {
        guard let dir = bundledFontsDirectory else { return nil }
        let url = dir.appendingPathComponent("LXGWWenKai-Regular.ttf")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var builtInEnglishFontURL: URL? {
        if let dir = bundledFontsDirectory {
            let bundled = dir.appendingPathComponent("times.ttf")
            if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        }
        let sysTimes = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Times New Roman.ttf")
        if FileManager.default.fileExists(atPath: sysTimes.path) { return sysTimes }
        return nil
    }

    // MARK: - Resolve Active Fonts

    static func resolveEnglishFont() -> ResolvedFont? {
        guard let url = builtInEnglishFontURL else { return nil }
        return makeResolved(url: url, displayName: "Times New Roman（锁定）", isCustom: false)
    }

    static func resolveBodyFont(settings: TypesettingSettings) -> ResolvedFont? {
        if let customPath = settings.customBodyFontPath,
           !customPath.isEmpty,
           FileManager.default.fileExists(atPath: customPath) {
            let url = URL(fileURLWithPath: customPath)
            let name = settings.customBodyFontName ?? url.lastPathComponent
            return makeResolved(url: url, displayName: name, isCustom: true)
        }
        guard let builtIn = builtInBodyFontURL else { return nil }
        return makeResolved(url: builtIn, displayName: "思源宋体（内置）", isCustom: false)
    }

    static func resolveKaitiFont(settings: TypesettingSettings) -> ResolvedFont? {
        if let customPath = settings.customKaitiFontPath,
           !customPath.isEmpty,
           FileManager.default.fileExists(atPath: customPath) {
            let url = URL(fileURLWithPath: customPath)
            let name = settings.customKaitiFontName ?? url.lastPathComponent
            return makeResolved(url: url, displayName: name, isCustom: true)
        }
        guard let builtIn = builtInKaitiFontURL else { return nil }
        return makeResolved(url: builtIn, displayName: "霞鹜文楷（内置）", isCustom: false)
    }

    private static func makeResolved(url: URL, displayName: String, isCustom: Bool) -> ResolvedFont {
        let ext = url.pathExtension.lowercased()
        let isOTF = (ext == "otf")
        return ResolvedFont(
            url: url,
            displayName: displayName,
            isCustom: isCustom,
            fileExtension: ext.isEmpty ? "ttf" : ext,
            mediaType: isOTF ? "font/otf" : "font/ttf",
            cssFormat: isOTF ? "opentype" : "truetype"
        )
    }

    static func cssFormat(forFilename filename: String) -> String {
        filename.lowercased().hasSuffix(".otf") ? "opentype" : "truetype"
    }

    // MARK: - Collect Character Sets for Smart Subsetting

    static func collectBookCharacterSets(project: BookProject) -> (bodyText: String, kaitiText: String, hasKaitiBlocks: Bool) {
        let conv = { (s: String) in ScriptConverter.convert(s, mode: project.settings.scriptConversion) }

        // Common ASCII + Chinese/CJK punctuation & structural labels so numbers, quotes, TOC & footnotes never miss glyphs
        let baseChars = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"
            + "，。、；：？！“”‘’「」『』（）《》〈〉【】〔〕︹︺︵︶——……·～　·－—–•◦❖*[]（）"
            + "目录封面注释第章节卷篇附录参考文献后记序言前言引论导论结语"

        var bodySet = Set<Character>(baseChars)
        var kaitiSet = Set<Character>(baseChars)
        var hasKaitiBlocks = false

        func append(_ text: String, to set: inout Set<Character>) {
            for ch in conv(text) {
                set.insert(ch)
            }
        }

        append(project.title, to: &bodySet)
        append(project.author, to: &bodySet)
        append(project.publisher, to: &bodySet)
        append(project.bookDescription, to: &bodySet)

        for chapter in project.chapters {
            append(chapter.title, to: &bodySet)
            for block in chapter.blocks {
                switch block.kind {
                case .kaitiQuote, .kaitiLetter:
                    hasKaitiBlocks = true
                    append(block.text, to: &kaitiSet)
                    // Also include in bodySet as a safe fallback for footnote markers/mixed spans
                    append(block.text, to: &bodySet)
                case .image:
                    if let cap = block.imageCaption {
                        append(cap, to: &bodySet)
                    }
                case .table:
                    if let rows = block.tableRows {
                        for row in rows {
                            for cell in row {
                                append(cell, to: &bodySet)
                            }
                        }
                    }
                case .heading1, .heading2, .heading3, .paragraph, .caption, .divider:
                    append(block.text, to: &bodySet)
                }
            }
            for fn in chapter.footnotes {
                append(fn.marker, to: &bodySet)
                append(fn.text, to: &bodySet)
            }
        }

        return (String(bodySet), String(kaitiSet), hasKaitiBlocks)
    }

    // MARK: - Prepare (Subset or Copy) Font for EPUB Export

    static func prepareFontForEPUB(
        resolved: ResolvedFont,
        baseName: String,
        usedText: String,
        shouldSubset: Bool,
        fontsDir: URL,
        tempDir: URL
    ) throws -> SubsetOutcome {
        let fm = FileManager.default
        let destFileName = "\(baseName).\(resolved.fileExtension)"
        let destURL = fontsDir.appendingPathComponent(destFileName)
        let origBytes = (try? fm.attributesOfItem(atPath: resolved.url.path)[.size] as? Int64) ?? 0

        if shouldSubset, let pyLibs = bundledPyLibsDirectory, let pythonURL = findPython3() {
            let charsFile = tempDir.appendingPathComponent("\(baseName)_chars.txt")
            try usedText.write(to: charsFile, atomically: true, encoding: .utf8)

            let proc = Process()
            proc.executableURL = pythonURL
            var env = ProcessInfo.processInfo.environment
            let existingPP = env["PYTHONPATH"] ?? ""
            env["PYTHONPATH"] = existingPP.isEmpty ? pyLibs.path : "\(pyLibs.path):\(existingPP)"
            env["PYTHONIOENCODING"] = "utf-8"
            proc.environment = env
            proc.arguments = [
                "-m", "fontTools.subset",
                resolved.url.path,
                "--text-file=\(charsFile.path)",
                "--output-file=\(destURL.path)",
                "--layout-features=*",
                "--notdef-outline",
                "--recommended-glyphs",
                "--name-IDs=*",
                "--name-legacy",
                "--name-languages=*"
            ]
            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0,
                   fm.fileExists(atPath: destURL.path),
                   let rawSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64),
                   rawSize > 1024 {
                    sanitizeFontMetadataForKindle(fontURL: destURL, familyName: baseName, pyLibs: pyLibs, pythonURL: pythonURL)
                    let finalSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? rawSize
                    return SubsetOutcome(
                        outputURL: destURL,
                        fileName: destFileName,
                        mediaType: resolved.mediaType,
                        cssFormat: resolved.cssFormat,
                        didSubset: true,
                        originalBytes: origBytes,
                        finalBytes: finalSize,
                        warning: nil
                    )
                }
            } catch {
                // Fall through to full-font copy fallback
            }
            try? fm.removeItem(at: destURL)
        }

        // Fallback: copy full font file directly so export never fails
        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: resolved.url, to: destURL)
        if let pyLibs = bundledPyLibsDirectory, let pythonURL = findPython3() {
            sanitizeFontMetadataForKindle(fontURL: destURL, familyName: baseName, pyLibs: pyLibs, pythonURL: pythonURL)
        }
        let finalSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? origBytes
        let warn = shouldSubset ? "「\(resolved.displayName)」子集裁剪未成功，已自动回退为完整嵌入。" : nil
        return SubsetOutcome(
            outputURL: destURL,
            fileName: destFileName,
            mediaType: resolved.mediaType,
            cssFormat: resolved.cssFormat,
            didSubset: false,
            originalBytes: origBytes,
            finalBytes: finalSize,
            warning: warn
        )
    }

    /// 清洗字体元数据以 100% 通过 Amazon Send to Kindle / KFX 校验：
    /// 1) 将 PostScript Name (nameID 6) 与 Family/FullName 统一规范为纯 ASCII（如 MoYunKaiti），
    ///    彻底解决部分中文字体因含中文 PostScript 名被 Send to Kindle 云端静默丢弃的问题
    /// 2) 将 OS/2.fsType 置 0（Installable Embedding），确保任意自定义中文字体均允许嵌入
    private static func sanitizeFontMetadataForKindle(
        fontURL: URL,
        familyName: String,
        pyLibs: URL,
        pythonURL: URL
    ) {
        let script = """
        import sys
        from fontTools.ttLib import TTFont
        path, fam = sys.argv[1], sys.argv[2]
        font = TTFont(path)
        if "OS/2" in font:
            font["OS/2"].fsType = 0
        if "name" in font:
            nt = font["name"]
            target_ids = {1, 2, 3, 4, 6, 16, 17}
            nt.names = [r for r in nt.names if r.nameID not in target_ids]
            entries = [
                (1, fam),
                (2, "Regular"),
                (3, f"{fam}-Regular"),
                (4, fam),
                (6, fam),
                (16, fam),
                (17, "Regular"),
            ]
            for nid, val in entries:
                nt.setName(val, nid, 3, 1, 0x0409)
                nt.setName(val, nid, 1, 0, 0)
        font.save(path)
        """
        let proc = Process()
        proc.executableURL = pythonURL
        var env = ProcessInfo.processInfo.environment
        let existingPP = env["PYTHONPATH"] ?? ""
        env["PYTHONPATH"] = existingPP.isEmpty ? pyLibs.path : "\(pyLibs.path):\(existingPP)"
        env["PYTHONIOENCODING"] = "utf-8"
        proc.environment = env
        proc.arguments = ["-c", script, fontURL.path, familyName]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    private static func findPython3() -> URL? {
        let candidates = [
            "/usr/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3"
        ]
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }
}
