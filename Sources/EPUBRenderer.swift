import Foundation

/// Kindle 级精排版 CSS & XHTML 渲染引擎
/// 同时服务于右侧 Kindle 实时仿真预览 与 最终 EPUB 3 导出，保证“所见即所得”
enum EPUBRenderer {

    // MARK: - CSS Generation

    private static func kaitiFontStack(hasEmbeddedKaiti: Bool) -> String {
        if hasEmbeddedKaiti {
            return "\"MoYunKaiti\", \"STKai\", \"KaiTi_GB2312\", \"KaiTi\", \"STKaiti\", \"Kaiti SC\", \"Kaiti TC\", \"DFKai-SB\", \"BiauKai\", cursive"
        }
        return "\"STKai\", \"KaiTi_GB2312\", \"KaiTi\", \"STKaiti\", \"Kaiti SC\", \"Kaiti TC\", \"DFKai-SB\", \"BiauKai\", cursive"
    }

    private static func kaitiInlineStyleAttribute(settings: TypesettingSettings, hasEmbeddedKaiti: Bool) -> String {
        guard settings.lockKaitiFont else { return "" }
        // 注意：Kindle KFX 编译器会丢弃含 `!important` 的行内 font-family，因此行内使用纯净声明 + cursive 楷体映射
        let stack = hasEmbeddedKaiti
            ? "'MoYunKaiti', 'STKai', 'KaiTi', 'STKaiti', 'Kaiti SC', cursive"
            : "'STKai', 'KaiTi', 'STKaiti', 'Kaiti SC', cursive"
        return " style=\"font-family: \(stack);\""
    }

    private static func englishFontStack(hasEmbeddedEnglish: Bool) -> String {
        if hasEmbeddedEnglish {
            return "\"MoYunEnglish\", \"Times New Roman\", \"Times\", Georgia, serif"
        }
        return "\"Times New Roman\", \"Times\", Georgia, serif"
    }

    private static func englishInlineStyleAttribute(isEnglish: Bool, hasEmbeddedEnglish: Bool) -> String {
        guard isEnglish else { return "" }
        let stack = hasEmbeddedEnglish
            ? "'MoYunEnglish', 'Times New Roman', 'Times', serif"
            : "'Times New Roman', 'Times', serif"
        return " style=\"font-family: \(stack);\""
    }

    static func generateCSS(
        settings: TypesettingSettings,
        language: String = "zh-CN",
        forPreview: Bool,
        previewTone: KindlePreviewTone = .paper,
        previewFontSizePx: Int = 16,
        embeddedBodyFontFilename: String? = nil,
        embeddedKaitiFontFilename: String? = nil,
        embeddedEnglishFontFilename: String? = nil
    ) -> String {
        let isVertical = settings.writingMode == .verticalRTL
        let isEnglish = language.lowercased().hasPrefix("en")

        var fontFaceRules: [String] = []

        if let engFile = embeddedEnglishFontFilename {
            let fontURL = forPreview ? engFile : "../Fonts/\(engFile)"
            let fmt = FontEmbedManager.cssFormat(forFilename: engFile)
            fontFaceRules.append("""
            @font-face {
                font-family: "MoYunEnglish";
                src: url("\(fontURL)") format("\(fmt)");
                font-weight: normal;
                font-style: normal;
            }
            """)
        }

        if let bodyFile = embeddedBodyFontFilename {
            let fontURL = forPreview ? bodyFile : "../Fonts/\(bodyFile)"
            let fmt = FontEmbedManager.cssFormat(forFilename: bodyFile)
            fontFaceRules.append("""
            @font-face {
                font-family: "MoYunBody";
                src: url("\(fontURL)") format("\(fmt)");
                font-weight: normal;
                font-style: normal;
            }
            """)
        }

        if let kaitiFile = embeddedKaitiFontFilename {
            let fontURL = forPreview ? kaitiFile : "../Fonts/\(kaitiFile)"
            let fmt = FontEmbedManager.cssFormat(forFilename: kaitiFile)
            fontFaceRules.append("""
            @font-face {
                font-family: "MoYunKaiti";
                src: url("\(fontURL)") format("\(fmt)");
                font-weight: normal;
                font-style: normal;
            }
            """)
        }

        let fontFaceRule = fontFaceRules.joined(separator: "\n\n")
        let hasEmbeddedBody = (embeddedBodyFontFilename != nil)
        let hasEmbeddedKaiti = (embeddedKaitiFontFilename != nil)
        let hasEmbeddedEnglish = (embeddedEnglishFontFilename != nil)
        let englishFamily = englishFontStack(hasEmbeddedEnglish: hasEmbeddedEnglish)
        let kaitiFamily = isEnglish ? englishFamily : kaitiFontStack(hasEmbeddedKaiti: hasEmbeddedKaiti)

        let bodyFamily: String
        let headingFamily: String
        if isEnglish {
            bodyFamily = englishFamily
            headingFamily = englishFamily
        } else {
            switch settings.theme {
            case .academic:
                bodyFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"Source Han Serif SC\", \"Songti SC\", \"STSong\", \"SimSun\", \"Noto Serif CJK SC\", Georgia, serif"
                    : "\"Songti SC\", \"STSong\", \"SimSun\", \"Noto Serif CJK SC\", Georgia, serif"
                headingFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"PingFang SC\", \"Heiti SC\", \"STHeiti\", \"Microsoft YaHei\", sans-serif"
                    : "\"PingFang SC\", \"Heiti SC\", \"STHeiti\", \"Microsoft YaHei\", sans-serif"
            case .classical:
                bodyFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"Source Han Serif SC\", \"Songti TC\", \"Songti SC\", \"STSong\", \"PMingLiU\", \"Noto Serif CJK TC\", serif"
                    : "\"Songti TC\", \"Songti SC\", \"STSong\", \"PMingLiU\", \"Noto Serif CJK TC\", serif"
                headingFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"Songti TC\", \"STSong\", \"Kaiti TC\", serif"
                    : "\"Songti TC\", \"STSong\", \"Kaiti TC\", serif"
            case .minimal:
                bodyFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"PingFang SC\", \"Hiragino Sans GB\", \"Noto Sans CJK SC\", -apple-system, sans-serif"
                    : "\"PingFang SC\", \"Hiragino Sans GB\", \"Noto Sans CJK SC\", -apple-system, sans-serif"
                headingFamily = hasEmbeddedBody
                    ? "\"MoYunBody\", \"PingFang SC\", \"Heiti SC\", -apple-system, sans-serif"
                    : "\"PingFang SC\", \"Heiti SC\", -apple-system, sans-serif"
            }
        }

        // Theme-specific visual rules
        let h1Style: String
        switch settings.theme {
        case .academic:
            h1Style = """
            font-family: \(headingFamily);
            font-size: 1.45em;
            font-weight: 700;
            text-align: left;
            margin: 1.2em 0 1.0em 0;
            padding-bottom: 0.35em;
            border-bottom: 1.5px solid #888888;
            line-height: 1.35;
            """
        case .classical:
            h1Style = """
            font-family: \(headingFamily);
            font-size: 1.55em;
            font-weight: 700;
            text-align: center;
            letter-spacing: 0.12em;
            margin: 1.4em 0 1.2em 0;
            padding: 0.4em 0;
            border-top: 1px solid #8c7a6b;
            border-bottom: 2px double #8c7a6b;
            line-height: 1.4;
            """
        case .minimal:
            h1Style = """
            font-family: \(headingFamily);
            font-size: 1.42em;
            font-weight: 600;
            text-align: left;
            margin: 1.2em 0 0.9em 0;
            line-height: 1.3;
            """
        }

        let indentRule = settings.indentFirstLine ? "2em" : "0"
        let paraSpacing = String(format: "%.2fem", settings.paragraphSpacing)
        let lineHeight = String(format: "%.2f", settings.lineHeight)

        let quoteBorderCSS = "margin: 0.95em 1.2em;"

        let letterFrameCSS = settings.kaitiLetterFrame
            ? "border: 1px solid rgba(130, 115, 95, 0.35); background-color: rgba(160, 140, 110, 0.06); padding: 0.95em 1.15em; margin: 1.0em 0.5em; border-radius: 3px;"
            : "margin: 1.0em 1.1em; padding: 0.6em 0.8em;"

        let writingModeCSS = isVertical
            ? """
            html, body {
                writing-mode: vertical-rl;
                -epub-writing-mode: vertical-rl;
                -webkit-writing-mode: vertical-rl;
                text-orientation: mixed;
                -webkit-text-orientation: mixed;
            }
            """
            : """
            html {
                writing-mode: horizontal-tb;
            }
            """

        // Preview-only colors (exported EPUB keeps transparent background so Kindle Day/Sepia/Dark modes work naturally!)
        let previewBodyColors: String
        if forPreview {
            let bg: String
            let fg: String
            switch previewTone {
            case .paper: bg = "#FAF9F5"; fg = "#1E1E1E"
            case .sepia: bg = "#F4ECD8"; fg = "#3B2F23"
            case .night: bg = "#1A1B1E"; fg = "#DCDAD3"
            }
            if isVertical {
                previewBodyColors = """
                html {
                    background-color: \(bg);
                    color: \(fg);
                    height: 100%;
                    overflow-x: auto;
                    overflow-y: hidden;
                }
                body {
                    background-color: \(bg);
                    color: \(fg);
                    font-size: \(previewFontSizePx)px;
                    height: 100vh;
                    box-sizing: border-box;
                    margin: 0;
                    padding: 26px 32px 26px 48px;
                }
                """
            } else {
                previewBodyColors = """
                html, body {
                    background-color: \(bg);
                    color: \(fg);
                    font-size: \(previewFontSizePx)px;
                    padding: 18px 22px 48px 22px;
                }
                """
            }
        } else {
            previewBodyColors = isVertical
                ? """
                body {
                    margin: 0;
                    padding: 2% 0;
                }
                """
                : """
                body {
                    margin: 0;
                    padding: 0 2%;
                }
                """
        }

        let verticalOverridesCSS = isVertical ? """
        /* 典雅古籍竖排专属规范（去花哨横线/边框、清爽竖列、顶部缩进2字、纵中横与浅灰楷体夹注） */
        h1.chapter-title {
            border: none;
            padding: 0.3em 0;
            margin: 0 0.6em 0 1.4em;
            text-align: left;
            letter-spacing: 0.14em;
            font-size: 1.48em;
            line-height: 1.5;
        }
        h2.section-title {
            margin: 0 0.8em 0 0.9em;
            letter-spacing: 0.08em;
        }
        h3.subsection-title {
            margin: 0 0.6em 0 0.7em;
        }
        p.body-p {
            text-indent: \(indentRule);
            margin: 0 0 0 \(paraSpacing);
        }
        blockquote.kaiti-quote {
            border: none;
            margin: 1.0em 0.7em 0.6em 0.9em;
            text-indent: \(indentRule);
        }
        div.kaiti-letter {
            border: none;
            background-color: transparent;
            padding: 0;
            margin: 1.0em 0.8em 0.6em 1.0em;
        }
        div.kaiti-letter p {
            margin: 0 0 0 0.4em;
            text-indent: \(indentRule);
        }
        figure.book-figure {
            margin: 0.6em 1.0em;
        }
        figure.book-figure img {
            max-height: 82vh;
            max-width: 100%;
            width: auto;
            height: auto;
        }
        figcaption, p.caption-p {
            margin: 0 0.35em 0 0.85em;
        }
        section.footnotes {
            margin: 0 1.8em 0 0;
            padding: 0 0.8em 0 0;
            border-top: none;
            border-right: 1px solid rgba(128,128,128,0.42);
        }
        aside.footnote-item {
            margin: 0 0 0 0.45em;
        }
        /* 纵中横（1-2 位阿拉伯数字与脚注上标，适配 Kindle KFX / Apple Books / 微信读书 / Kobo） */
        span.tcy, a.noteref {
            text-combine-upright: all;
            -webkit-text-combine: horizontal;
            -epub-text-combine: horizontal;
            font-variant-numeric: lining-nums;
        }
        a.noteref {
            vertical-align: baseline;
            line-height: 1;
            font-size: 0.74em;
            padding: 2px 0;
        }
        /* 古籍双行小字夹注 -> 浅灰小号楷体行内注释（全阅读器 100% 稳定兼容） */
        span.vertical-inline-note {
            font-family: \(kaitiFamily);
            font-size: 0.84em;
            opacity: 0.78;
        }
        /* 竖排六角括号 ︹…︺ 显式回退思源宋体，确保楷体_GB2312 等缺 FE39/FE3A 字形的字体也能 100% 清晰竖直显示 */
        span.v-bracket,
        blockquote.kaiti-quote span.v-bracket,
        div.kaiti-letter span.v-bracket {
            font-family: \(bodyFamily) !important;
        }
        """ : ""

        return """
        \(fontFaceRule)
        \(writingModeCSS)

        body {
            font-family: \(bodyFamily);
            line-height: \(lineHeight);
            text-align: justify;
            word-break: break-word;
            hyphens: auto;
            -webkit-hyphens: auto;
        }
        \(previewBodyColors)

        h1.chapter-title {
            \(h1Style)
            page-break-after: avoid;
            break-after: avoid;
        }

        h2.section-title {
            font-family: \(headingFamily);
            font-size: 1.18em;
            font-weight: 700;
            margin: 1.25em 0 0.55em 0;
            line-height: 1.4;
            page-break-after: avoid;
            break-after: avoid;
        }

        h3.subsection-title {
            font-family: \(headingFamily);
            font-size: 1.04em;
            font-weight: 700;
            margin: 1.0em 0 0.45em 0;
            line-height: 1.4;
            page-break-after: avoid;
            break-after: avoid;
        }

        p.body-p {
            text-indent: \(indentRule);
            margin: 0 0 \(paraSpacing) 0;
            orphans: 2;
            widows: 2;
        }

        /* 楷体大段引文（史料、文献、学术引文）—— Kindle KFX 安全规范（无 !important，结尾 cursive 映射 Kindle 楷体） */
        blockquote.kaiti-quote,
        blockquote.kaiti-quote p,
        blockquote.kaiti-quote span {
            font-family: \(kaitiFamily);
        }
        blockquote.kaiti-quote {
            font-size: 0.96em;
            line-height: 1.72;
            text-indent: \(indentRule);
            \(quoteBorderCSS)
            orphans: 2;
            widows: 2;
        }

        /* 楷体信件 / 电文 / 日记 —— Kindle KFX 安全规范 */
        div.kaiti-letter,
        div.kaiti-letter p,
        div.kaiti-letter span {
            font-family: \(kaitiFamily);
        }
        div.kaiti-letter {
            font-size: 0.96em;
            line-height: 1.75;
            \(letterFrameCSS)
            page-break-inside: avoid;
            break-inside: avoid;
        }

        /* 微信读书 / Apple Books（WebKit/Blink 内核）增强锁定，Kindle KFX 会安全忽略此块而不丢弃上方基础规则 */
        \(isEnglish ? """
        @supports (-webkit-appearance: none) {
            body, p, p.body-p, h1, h2, h3, blockquote, div.kaiti-letter, figcaption, aside.footnote-item {
                font-family: \(englishFamily) !important;
            }
        }
        """ : (settings.lockKaitiFont ? """
        @supports (-webkit-appearance: none) {
            blockquote.kaiti-quote,
            blockquote.kaiti-quote p,
            blockquote.kaiti-quote span,
            div.kaiti-letter,
            div.kaiti-letter p,
            div.kaiti-letter span,
            span.vertical-inline-note {
                font-family: \(kaitiFamily) !important;
            }
        }
        """ : ""))
        div.kaiti-letter p {
            margin: 0 0 0.4em 0;
            text-indent: \(indentRule);
        }
        div.kaiti-letter p:first-child {
            text-indent: 0;
        }

        /* 插图与图注防分页断开（图注跟随正文换字，不锁定楷体） */
        figure.book-figure {
            margin: 1.1em auto;
            text-align: center;
            page-break-inside: avoid;
            break-inside: avoid;
        }
        figure.book-figure img {
            max-width: 100%;
            height: auto;
            display: block;
            margin: 0 auto;
        }
        figcaption, p.caption-p {
            font-size: 0.86em;
            text-align: center;
            text-indent: 0;
            margin: 0.45em 0 0.9em 0;
            opacity: 0.82;
            line-height: 1.5;
        }

        /* 学术三线表 */
        table.book-table {
            width: 100%;
            border-collapse: collapse;
            margin: 1.0em 0;
            font-size: 0.88em;
            line-height: 1.45;
            border-top: 1.5px solid #555555;
            border-bottom: 1.5px solid #555555;
            page-break-inside: avoid;
            break-inside: avoid;
        }
        table.book-table thead th {
            font-weight: 700;
            padding: 0.45em 0.5em;
            border-bottom: 1px solid #777777;
            text-align: left;
        }
        table.book-table tbody td {
            padding: 0.4em 0.5em;
            border-bottom: 0.5px solid rgba(128,128,128,0.25);
            vertical-align: top;
        }

        /* 节间装饰分隔 */
        div.section-divider {
            text-align: center;
            margin: 1.2em 0;
            letter-spacing: 0.4em;
            opacity: 0.65;
            font-size: 0.9em;
        }

        /* Kindle 原生弹窗脚注上标（脚注跟随正文换字） */
        a.noteref {
            font-size: 0.72em;
            vertical-align: super;
            line-height: 0;
            text-decoration: none;
            color: #2B5B84;
            padding: 0 2px;
            font-weight: 600;
        }
        section.footnotes {
            margin-top: 2.0em;
            padding-top: 0.8em;
            border-top: 1px solid rgba(128,128,128,0.45);
            font-size: 0.86em;
            line-height: 1.55;
        }
        section.footnotes h4 {
            font-family: \(headingFamily);
            font-size: 0.95em;
            margin: 0 0 0.6em 0;
            opacity: 0.85;
        }
        aside.footnote-item {
            margin: 0 0 0.45em 0;
            text-indent: 0;
        }
        a.fn-back {
            text-decoration: none;
            color: #2B5B84;
            font-weight: 600;
            margin-right: 0.3em;
        }
        \(verticalOverridesCSS)
        """
    }

    // MARK: - Chapter XHTML Rendering

    static func renderChapterXHTML(
        chapter: BookChapter,
        chapterIndex: Int,
        language: String = "zh-CN",
        settings: TypesettingSettings,
        imageSrcResolver: (ContentBlock) -> String?,
        forPreview: Bool,
        previewTone: KindlePreviewTone = .paper,
        previewFontSizePx: Int = 16,
        embeddedBodyFontFilename: String? = nil,
        embeddedKaitiFontFilename: String? = nil,
        embeddedEnglishFontFilename: String? = nil
    ) -> String {
        let isVertical = (settings.writingMode == .verticalRTL)
        let isEnglish = language.lowercased().hasPrefix("en")
        let applyVerticalTransforms = isVertical && !isEnglish
        let conv = { (s: String) -> String in
            let converted = ScriptConverter.convert(s, mode: settings.scriptConversion)
            return applyVerticalTransforms ? convertQuotesForVertical(converted) : converted
        }
        let titleEsc = applyVerticalTransforms ? formatVerticalInlineHTML(conv(chapter.title), wrapInlineNotes: false) : escapeXML(conv(chapter.title))
        let chPrefix = "ch\(chapterIndex)"
        let englishInline = englishInlineStyleAttribute(isEnglish: isEnglish, hasEmbeddedEnglish: embeddedEnglishFontFilename != nil)
        let kaitiInline = isEnglish ? englishInline : kaitiInlineStyleAttribute(settings: settings, hasEmbeddedKaiti: embeddedKaitiFontFilename != nil)

        var bodyParts: [String] = []
        bodyParts.append("<h1 class=\"chapter-title\"\(englishInline)>\(titleEsc)</h1>")

        // Build lookup for footnotes so inline markers link cleanly
        let footnoteMap = Dictionary(grouping: chapter.footnotes, by: \.marker)

        for block in chapter.blocks {
            let converted = conv(block.text)
            switch block.kind {
            case .heading1:
                let h = applyVerticalTransforms ? formatVerticalInlineHTML(converted, wrapInlineNotes: false) : escapeXML(converted)
                bodyParts.append("<h1 class=\"chapter-title\"\(englishInline)>\(h)</h1>")
            case .heading2:
                let h = applyVerticalTransforms ? formatVerticalInlineHTML(converted, wrapInlineNotes: false) : escapeXML(converted)
                bodyParts.append("<h2 class=\"section-title\"\(englishInline)>\(h)</h2>")
            case .heading3:
                let h = applyVerticalTransforms ? formatVerticalInlineHTML(converted, wrapInlineNotes: false) : escapeXML(converted)
                bodyParts.append("<h3 class=\"subsection-title\"\(englishInline)>\(h)</h3>")
            case .paragraph:
                let htmlText = renderTextWithFootnotes(converted, chPrefix: chPrefix, hasFootnote: { footnoteMap[$0] != nil }, popupEnabled: settings.kindlePopupFootnotes, isVertical: applyVerticalTransforms)
                bodyParts.append("<p class=\"body-p\"\(englishInline)>\(htmlText)</p>")
            case .kaitiQuote:
                let htmlText = renderTextWithFootnotes(converted, chPrefix: chPrefix, hasFootnote: { footnoteMap[$0] != nil }, popupEnabled: settings.kindlePopupFootnotes, isVertical: applyVerticalTransforms)
                bodyParts.append("<blockquote class=\"kaiti-quote\"\(kaitiInline)>\(htmlText)</blockquote>")
            case .kaitiLetter:
                let lines = converted.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let inner = lines.map { line -> String in
                    let h = renderTextWithFootnotes(line, chPrefix: chPrefix, hasFootnote: { footnoteMap[$0] != nil }, popupEnabled: settings.kindlePopupFootnotes, isVertical: applyVerticalTransforms)
                    return "<p\(kaitiInline)>\(h)</p>"
                }.joined(separator: "\n")
                bodyParts.append("<div class=\"kaiti-letter\"\(kaitiInline)>\n\(inner)\n</div>")
            case .caption:
                let h = applyVerticalTransforms ? formatVerticalInlineHTML(converted, wrapInlineNotes: false) : escapeXML(converted)
                bodyParts.append("<p class=\"caption-p\"\(englishInline)>\(h)</p>")
            case .image:
                if let src = imageSrcResolver(block) {
                    let rawCap = TextFidelityEngine.isAutoPlaceholderImageCaption(block.imageCaption) ? "" : (block.imageCaption ?? "")
                    let cap = conv(rawCap)
                    let capHTML = cap.isEmpty ? "" : "<figcaption>\(escapeXML(cap))</figcaption>"
                    bodyParts.append("<figure class=\"book-figure\"><img src=\"\(src)\" alt=\"\(escapeXML(cap))\"/>\(capHTML)</figure>")
                }
            case .table:
                if let rows = block.tableRows, !rows.isEmpty {
                    bodyParts.append(renderTableHTML(rows: rows, conv: conv))
                }
            case .divider:
                let sym = (settings.theme == .classical || isVertical) ? "❖ ❖ ❖" : "* * *"
                bodyParts.append("<div class=\"section-divider\">\(sym)</div>")
            }
        }

        // Footnotes section (EPUB 3 standard for Kindle Popup Footnotes)
        if !chapter.footnotes.isEmpty {
            var fnParts: [String] = []
            fnParts.append("<section class=\"footnotes\" epub:type=\"footnotes\">")
            fnParts.append("<h4>\(isEnglish ? "Notes" : conv("注释"))</h4>")
            for fn in chapter.footnotes {
                let fnID = "fn-\(chPrefix)-\(sanitizeID(fn.marker))"
                let refID = "ref-\(chPrefix)-\(sanitizeID(fn.marker))"
                let fnText = applyVerticalTransforms ? formatVerticalInlineHTML(conv(fn.text), wrapInlineNotes: false) : escapeXML(conv(fn.text))
                let markerDisp = applyVerticalTransforms ? "<span class=\"tcy\">[\(escapeXML(fn.marker))]</span>" : "[\(escapeXML(fn.marker))]"
                if settings.kindlePopupFootnotes {
                    fnParts.append("<aside class=\"footnote-item\" epub:type=\"footnote\" id=\"\(fnID)\"><p\(englishInline)><a class=\"fn-back\" href=\"#\(refID)\">\(markerDisp)</a> \(fnText)</p></aside>")
                } else {
                    fnParts.append("<div class=\"footnote-item\" id=\"\(fnID)\"><p\(englishInline)><a class=\"fn-back\" href=\"#\(refID)\">\(markerDisp)</a> \(fnText)</p></div>")
                }
            }
            fnParts.append("</section>")
            bodyParts.append(fnParts.joined(separator: "\n"))
        }

        let bodyContent = bodyParts.joined(separator: "\n")

        if forPreview {
            let css = generateCSS(
                settings: settings,
                language: language,
                forPreview: true,
                previewTone: previewTone,
                previewFontSizePx: previewFontSizePx,
                embeddedBodyFontFilename: embeddedBodyFontFilename,
                embeddedKaitiFontFilename: embeddedKaitiFontFilename,
                embeddedEnglishFontFilename: embeddedEnglishFontFilename
            )
            let verticalScrollJS = isVertical ? """
            window.addEventListener('load', function() {
                window.scrollTo(document.documentElement.scrollWidth, 0);
            });
            window.addEventListener('wheel', function(e) {
                if (Math.abs(e.deltaY) > Math.abs(e.deltaX)) {
                    e.preventDefault();
                    window.scrollBy(-e.deltaY, 0);
                }
            }, { passive: false });
            """ : ""
            // Interactive Kindle Popup Footnote simulator for the macOS preview pane ONLY
            let previewScript = """
            <style>
            #kindle-fn-modal {
                position: fixed;
                left: 14px; right: 14px; bottom: 14px;
                background: rgba(252, 250, 244, 0.98);
                color: #1e1e1e;
                border: 1px solid #bbb;
                border-radius: 10px;
                box-shadow: 0 8px 24px rgba(0,0,0,0.22);
                padding: 12px 14px;
                font-size: 13px;
                line-height: 1.55;
                display: none;
                z-index: 9999;
                writing-mode: horizontal-tb;
            }
            #kindle-fn-modal .fn-header {
                display: flex; justify-content: space-between; align-items: center;
                font-weight: 700; margin-bottom: 6px; color: #2B5B84;
            }
            #kindle-fn-modal button {
                border: none; background: #eee; border-radius: 4px; padding: 2px 8px; cursor: pointer;
            }
            </style>
            <div id="kindle-fn-modal">
                <div class="fn-header"><span>Kindle 弹窗脚注预览</span><button onclick="document.getElementById('kindle-fn-modal').style.display='none'">关闭</button></div>
                <div id="kindle-fn-body"></div>
            </div>
            <script>
            \(verticalScrollJS)
            document.addEventListener('click', function(e) {
                var a = e.target.closest('a.noteref');
                if (!a) return;
                e.preventDefault();
                var targetId = a.getAttribute('href').replace('#', '');
                var target = document.getElementById(targetId);
                if (target) {
                    document.getElementById('kindle-fn-body').innerHTML = target.innerText;
                    document.getElementById('kindle-fn-modal').style.display = 'block';
                }
            });
            </script>
            """
            let safeLang = language.isEmpty ? "zh-CN" : language
            return """
            <!DOCTYPE html>
            <html lang="\(safeLang)">
            <head>
                <meta charset="utf-8"/>
                <style>\(css)</style>
            </head>
            <body>
                \(bodyContent)
                \(previewScript)
            </body>
            </html>
            """
        } else {
            let safeLang = language.isEmpty ? "zh-CN" : language
            return """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(safeLang)" lang="\(safeLang)">
            <head>
                <meta charset="utf-8"/>
                <title>\(escapeXML(conv(chapter.title)))</title>
                <link rel="stylesheet" type="text/css" href="../Styles/book.css"/>
            </head>
            <body>
                \(bodyContent)
            </body>
            </html>
            """
        }
    }

    // MARK: - Vertical Typography Helpers (Corner Quotes, Vertical Six-Angle Brackets ︹︺, Tate-Chu-Yoko 1-2 Digits, Ancient Inline Notes)

    /// 竖排自动将横排弯引号 “”/‘’ 转为传统直角引号 「」/『』，
    /// 并将中英文圆括号 () / （） 与六角括号 〔〕 统一转为中华书局古籍点校本风格的竖排六角括号 ︹…︺（严格保留原书简/繁体字符不变）
    static func convertQuotesForVertical(_ text: String) -> String {
        text
            .replacingOccurrences(of: "“", with: "「")
            .replacingOccurrences(of: "”", with: "」")
            .replacingOccurrences(of: "‘", with: "『")
            .replacingOccurrences(of: "’", with: "』")
            .replacingOccurrences(of: "（", with: "︹")
            .replacingOccurrences(of: "）", with: "︺")
            .replacingOccurrences(of: "(", with: "︹")
            .replacingOccurrences(of: ")", with: "︺")
            .replacingOccurrences(of: "〔", with: "︹")
            .replacingOccurrences(of: "〕", with: "︺")
    }

    /// 竖排行内精排：
    /// 1) 1–2 位独立阿拉伯数字自动包裹 `<span class="tcy">` 纵中横（4 位年份如 1949 与英文自然顺转）
    /// 2) 古籍双行小字夹注 `︹……︺`（>= 6 字）自动包裹 `<span class="vertical-inline-note">` 浅灰小号楷体行内注释
    /// 3) 为 `︹` / `︺` 显式回退到思源宋体竖排字形（确保 `KaiTi_GB2312` 等无 FE39/FE3A 字形的字体也能 100% 清晰显示且绝不出现豆腐块）
    static func formatVerticalInlineHTML(_ plainText: String, wrapInlineNotes: Bool = true) -> String {
        let escaped = escapeXML(plainText)
        var out = escaped
        // 1. Wrap 1-2 digit standalone Arabic numbers in <span class="tcy">
        if let numRx = try? NSRegularExpression(pattern: #"(?<![0-9A-Za-z\.&;])(\d{1,2})(?![0-9A-Za-z\.])"#) {
            out = numRx.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: "<span class=\"tcy\">$1</span>"
            )
        }
        // 2. Wrap ancient parenthetical inline annotations ︹……︺ (>= 6 chars) in <span class="vertical-inline-note">
        if wrapInlineNotes,
           let noteRx = try? NSRegularExpression(pattern: #"︹([^︹︺]{6,220})︺"#) {
            out = noteRx.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: "<span class=\"vertical-inline-note\">︹$1︺</span>"
            )
        }
        // 3. Ensure ︹ / ︺ always render with a font that contains U+FE39 / U+FE3A (SourceHanSerifSC / Songti SC)
        out = out
            .replacingOccurrences(of: "︹", with: "<span class=\"v-bracket\">︹</span>")
            .replacingOccurrences(of: "︺", with: "<span class=\"v-bracket\">︺</span>")
        return out
    }

    // MARK: - Helpers

    private static func renderTableHTML(rows: [[String]], conv: (String) -> String) -> String {
        guard let header = rows.first else { return "" }
        let ths = header.map { "<th>\(escapeXML(conv($0)))</th>" }.joined()
        let bodyRows = rows.dropFirst().map { row in
            let tds = row.map { "<td>\(escapeXML(conv($0)))</td>" }.joined()
            return "<tr>\(tds)</tr>"
        }.joined(separator: "\n")
        return """
        <table class="book-table">
            <thead><tr>\(ths)</tr></thead>
            <tbody>\(bodyRows)</tbody>
        </table>
        """
    }

    private static func renderTextWithFootnotes(
        _ rawText: String,
        chPrefix: String,
        hasFootnote: (String) -> Bool,
        popupEnabled: Bool,
        isVertical: Bool = false
    ) -> String {
        let text = TextFidelityEngine.cleanPaddleLaTeXFootnotes(rawText)
        let formatSeg: (String) -> String = { seg in
            isVertical ? formatVerticalInlineHTML(seg, wrapInlineNotes: true) : escapeXML(seg)
        }
        // Split around [[fn:N]] tokens
        guard let regex = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else {
            return formatSeg(text)
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        if matches.isEmpty { return formatSeg(text) }

        var output = ""
        var lastLoc = 0
        for match in matches {
            if match.range.location > lastLoc {
                let segment = nsText.substring(with: NSRange(location: lastLoc, length: match.range.location - lastLoc))
                output += formatSeg(segment)
            }
            let marker = nsText.substring(with: match.range(at: 1))
            if hasFootnote(marker) {
                let fnID = "fn-\(chPrefix)-\(sanitizeID(marker))"
                let refID = "ref-\(chPrefix)-\(sanitizeID(marker))"
                let epubAttr = popupEnabled ? " epub:type=\"noteref\"" : ""
                let label = isVertical ? escapeXML(marker) : "[\(escapeXML(marker))]"
                output += "<a class=\"noteref\"\(epubAttr) id=\"\(refID)\" href=\"#\(fnID)\">\(label)</a>"
            } else {
                output += isVertical ? "<span class=\"tcy\">[\(escapeXML(marker))]</span>" : "<sup>[\(escapeXML(marker))]</sup>"
            }
            lastLoc = match.range.location + match.range.length
        }
        if lastLoc < nsText.length {
            output += formatSeg(nsText.substring(from: lastLoc))
        }
        return output
    }

    static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func sanitizeID(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return s.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }
}
