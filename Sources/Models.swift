import Foundation
import AppKit

// MARK: - Enums

enum BookTheme: String, CaseIterable, Identifiable, Codable {
    case academic = "学术专著"
    case classical = "典雅古籍"
    case minimal = "现代极简"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .academic: return "宋体正文 · 楷体引文 · 三线表与学术注"
        case .classical: return "疏朗行距 · 典雅题头 · 支持传统竖排"
        case .minimal: return "清爽现代 · 均衡留白 · 中英文通用"
        }
    }
}

enum WritingMode: String, CaseIterable, Identifiable, Codable {
    case horizontal = "现代横排"
    case verticalRTL = "传统竖排"

    var id: String { rawValue }
}

enum ScriptConversion: String, CaseIterable, Identifiable, Codable {
    case preserve = "保持原字"
    case toSimplified = "繁转简"
    case toTraditional = "简转繁"

    var id: String { rawValue }
}

enum KaitiStyleMode: String, CaseIterable, Identifiable, Codable {
    case systemStack = "Kindle 系统楷体栈（体积小）"
    case embeddedFont = "嵌入自定义楷体字体（100%还原）"

    var id: String { rawValue }
}

enum BlockKind: String, CaseIterable, Identifiable, Codable {
    case heading1 = "一级标题"
    case heading2 = "二级标题"
    case heading3 = "三级标题"
    case paragraph = "正文"
    case kaitiQuote = "楷体引文"
    case kaitiLetter = "楷体信件"
    case caption = "图注/表注"
    case image = "插图/公式"
    case table = "表格"
    case divider = "节间分隔"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .heading1: return "H1"
        case .heading2: return "H2"
        case .heading3: return "H3"
        case .paragraph: return "正文"
        case .kaitiQuote: return "楷体引文"
        case .kaitiLetter: return "楷体信件"
        case .caption: return "图注"
        case .image: return "插图"
        case .table: return "表格"
        case .divider: return "分隔"
        }
    }

    var badgeColorName: String {
        switch self {
        case .heading1, .heading2, .heading3: return "indigo"
        case .paragraph: return "gray"
        case .kaitiQuote: return "teal"
        case .kaitiLetter: return "orange"
        case .caption: return "brown"
        case .image: return "blue"
        case .table: return "green"
        case .divider: return "secondary"
        }
    }

    var isKaiti: Bool {
        self == .kaitiQuote || self == .kaitiLetter
    }
}

enum KindlePreviewTone: String, CaseIterable, Identifiable {
    case paper = "纸白"
    case sepia = "暖黄"
    case night = "夜间"

    var id: String { rawValue }
}

enum PDFImportMode: String, CaseIterable, Identifiable, Codable {
    case offlineOnly = "offlineOnly"
    case aiDualModelPipeline = "aiDualModelPipeline"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .offlineOnly: return "纯离线解析"
        case .aiDualModelPipeline: return "PaddleOCR + AI 实时精排"
        }
    }

    var shortTag: String {
        switch self {
        case .offlineOnly: return "本地提取 + 离线 OCR + 自动插图"
        case .aiDualModelPipeline: return "百度 PaddleOCR 分段识图 → 文本 AI 实时接力精排（自动插图 · 续传）"
        }
    }

    var iconName: String {
        switch self {
        case .offlineOnly: return "laptopcomputer"
        case .aiDualModelPipeline: return "sparkles.rectangle.stack"
        }
    }

    static func fromStored(_ raw: String?) -> PDFImportMode {
        guard let raw = raw else { return .offlineOnly }
        if raw == "offlineOnly" { return .offlineOnly }
        return .aiDualModelPipeline
    }
}

// MARK: - Settings

struct TypesettingSettings: Codable, Equatable {
    var theme: BookTheme = .academic
    var writingMode: WritingMode = .horizontal
    var scriptConversion: ScriptConversion = .preserve

    var indentFirstLine: Bool = true
    var paragraphSpacing: Double = 0.55
    var lineHeight: Double = 1.75

    // 字体嵌入与楷体锁定（默认全嵌入思源宋体 + 霞鹜文楷子集，并锁定楷体引文与书信）
    var embedBodyFont: Bool = true
    var customBodyFontPath: String? = nil
    var customBodyFontName: String? = nil

    var embedKaitiFont: Bool = true
    var lockKaitiFont: Bool = true
    var subsetEmbeddedFonts: Bool = true

    var kaitiStyleMode: KaitiStyleMode = .embeddedFont
    var customKaitiFontPath: String? = nil
    var customKaitiFontName: String? = nil
    var kaitiQuoteLeftBorder: Bool = false
    var kaitiLetterFrame: Bool = true

    var kindlePopupFootnotes: Bool = true
    var compressImagesForSendToKindle: Bool = true
    var maxImageWidth: Int = 1200

    // Extraction options
    var removeHeadersFooters: Bool = true
    var detectTwoColumn: Bool = true
    var autoDetectKaitiQuotes: Bool = true
    var forceOCR: Bool = false
    var extractImages: Bool = true

    enum CodingKeys: String, CodingKey {
        case theme, writingMode, scriptConversion
        case indentFirstLine, paragraphSpacing, lineHeight
        case embedBodyFont, customBodyFontPath, customBodyFontName
        case embedKaitiFont, lockKaitiFont, subsetEmbeddedFonts
        case kaitiStyleMode, customKaitiFontPath, customKaitiFontName, kaitiQuoteLeftBorder, kaitiLetterFrame
        case kindlePopupFootnotes, compressImagesForSendToKindle, maxImageWidth
        case removeHeadersFooters, detectTwoColumn, autoDetectKaitiQuotes, forceOCR, extractImages
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.theme = (try? c.decode(BookTheme.self, forKey: .theme)) ?? .academic
        self.writingMode = (try? c.decode(WritingMode.self, forKey: .writingMode)) ?? .horizontal
        self.scriptConversion = (try? c.decode(ScriptConversion.self, forKey: .scriptConversion)) ?? .preserve
        self.indentFirstLine = (try? c.decode(Bool.self, forKey: .indentFirstLine)) ?? true
        self.paragraphSpacing = (try? c.decode(Double.self, forKey: .paragraphSpacing)) ?? 0.55
        self.lineHeight = (try? c.decode(Double.self, forKey: .lineHeight)) ?? 1.75

        self.embedBodyFont = (try? c.decode(Bool.self, forKey: .embedBodyFont)) ?? true
        self.customBodyFontPath = try? c.decode(String.self, forKey: .customBodyFontPath)
        self.customBodyFontName = try? c.decode(String.self, forKey: .customBodyFontName)

        self.embedKaitiFont = (try? c.decode(Bool.self, forKey: .embedKaitiFont)) ?? true
        self.lockKaitiFont = (try? c.decode(Bool.self, forKey: .lockKaitiFont)) ?? true
        self.subsetEmbeddedFonts = (try? c.decode(Bool.self, forKey: .subsetEmbeddedFonts)) ?? true

        self.kaitiStyleMode = (try? c.decode(KaitiStyleMode.self, forKey: .kaitiStyleMode)) ?? .embeddedFont
        self.customKaitiFontPath = try? c.decode(String.self, forKey: .customKaitiFontPath)
        self.customKaitiFontName = try? c.decode(String.self, forKey: .customKaitiFontName)
        self.kaitiQuoteLeftBorder = (try? c.decode(Bool.self, forKey: .kaitiQuoteLeftBorder)) ?? false
        self.kaitiLetterFrame = (try? c.decode(Bool.self, forKey: .kaitiLetterFrame)) ?? true

        self.kindlePopupFootnotes = (try? c.decode(Bool.self, forKey: .kindlePopupFootnotes)) ?? true
        self.compressImagesForSendToKindle = (try? c.decode(Bool.self, forKey: .compressImagesForSendToKindle)) ?? true
        self.maxImageWidth = (try? c.decode(Int.self, forKey: .maxImageWidth)) ?? 1200

        self.removeHeadersFooters = (try? c.decode(Bool.self, forKey: .removeHeadersFooters)) ?? true
        self.detectTwoColumn = (try? c.decode(Bool.self, forKey: .detectTwoColumn)) ?? true
        self.autoDetectKaitiQuotes = (try? c.decode(Bool.self, forKey: .autoDetectKaitiQuotes)) ?? true
        self.forceOCR = (try? c.decode(Bool.self, forKey: .forceOCR)) ?? false
        self.extractImages = (try? c.decode(Bool.self, forKey: .extractImages)) ?? true
    }
}

// MARK: - Book Structure

struct FootnoteItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var marker: String
    var text: String
    var sourcePage: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, marker, text, sourcePage
    }

    init(id: UUID = UUID(), marker: String, text: String, sourcePage: Int? = nil) {
        self.id = id
        self.marker = marker
        self.text = text
        self.sourcePage = sourcePage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.marker = (try? c.decode(String.self, forKey: .marker)) ?? "1"
        self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        self.sourcePage = try? c.decode(Int.self, forKey: .sourcePage)
    }
}

struct ContentBlock: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: BlockKind
    var text: String
    var imageData: Data? = nil
    var imageCaption: String? = nil
    var tableRows: [[String]]? = nil
    var sourcePage: Int = 1
    var isFromOCR: Bool = false
    var autoTagNote: String? = nil
    var hasLayoutQuoteSignal: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, kind, text, imageData, imageCaption, tableRows, sourcePage, isFromOCR, autoTagNote, hasLayoutQuoteSignal
    }

    init(
        id: UUID = UUID(),
        kind: BlockKind,
        text: String,
        imageData: Data? = nil,
        imageCaption: String? = nil,
        tableRows: [[String]]? = nil,
        sourcePage: Int = 1,
        isFromOCR: Bool = false,
        autoTagNote: String? = nil,
        hasLayoutQuoteSignal: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imageData = imageData
        self.imageCaption = imageCaption
        self.tableRows = tableRows
        self.sourcePage = sourcePage
        self.isFromOCR = isFromOCR
        self.autoTagNote = autoTagNote
        self.hasLayoutQuoteSignal = hasLayoutQuoteSignal
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.kind = (try? c.decode(BlockKind.self, forKey: .kind)) ?? .paragraph
        self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        self.imageData = try? c.decode(Data.self, forKey: .imageData)
        self.imageCaption = try? c.decode(String.self, forKey: .imageCaption)
        self.tableRows = try? c.decode([[String]].self, forKey: .tableRows)
        self.sourcePage = (try? c.decode(Int.self, forKey: .sourcePage)) ?? 1
        self.isFromOCR = (try? c.decode(Bool.self, forKey: .isFromOCR)) ?? false
        self.autoTagNote = try? c.decode(String.self, forKey: .autoTagNote)
        self.hasLayoutQuoteSignal = (try? c.decode(Bool.self, forKey: .hasLayoutQuoteSignal)) ?? false
    }
}

enum QualityIssueCategory: String, CaseIterable, Identifiable, Codable {
    case fidelityBlocked = "拦截疑似改写"
    case footnoteMismatch = "脚注不匹配"
    case numberingGap = "序号断层"
    case deduped = "已去重/去叠词"
    case ocrRuleFixed = "学术词表修正"

    var id: String { rawValue }
}

struct QualityIssue: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var category: QualityIssueCategory
    var chapterID: UUID? = nil
    var blockID: UUID? = nil
    var chapterTitle: String = ""
    var page: Int? = nil
    var summary: String
    var detail: String = ""
}

struct BookChapter: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var level: Int = 1 // 1, 2, 3
    var blocks: [ContentBlock] = []
    var footnotes: [FootnoteItem] = []
}

struct BookProject: Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "未命名书籍"
    var author: String = "佚名"
    var publisher: String = ""
    var isbn: String = ""
    var language: String = "zh-CN"
    var bookDescription: String = ""
    var coverImageData: Data? = nil

    var sourcePDFPath: String? = nil
    var totalPages: Int = 0
    var textPageCount: Int = 0
    var ocrPageCount: Int = 0

    var chapters: [BookChapter] = []
    var settings: TypesettingSettings = TypesettingSettings()
    var qualityIssues: [QualityIssue] = []

    enum CodingKeys: String, CodingKey {
        case id, title, author, publisher, isbn, language, bookDescription, coverImageData
        case sourcePDFPath, totalPages, textPageCount, ocrPageCount, chapters, settings, qualityIssues
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "未命名书籍"
        self.author = (try? c.decode(String.self, forKey: .author)) ?? "佚名"
        self.publisher = (try? c.decode(String.self, forKey: .publisher)) ?? ""
        self.isbn = (try? c.decode(String.self, forKey: .isbn)) ?? ""
        self.language = (try? c.decode(String.self, forKey: .language)) ?? "zh-CN"
        self.bookDescription = (try? c.decode(String.self, forKey: .bookDescription)) ?? ""
        self.coverImageData = try? c.decode(Data.self, forKey: .coverImageData)
        self.sourcePDFPath = try? c.decode(String.self, forKey: .sourcePDFPath)
        self.totalPages = (try? c.decode(Int.self, forKey: .totalPages)) ?? 0
        self.textPageCount = (try? c.decode(Int.self, forKey: .textPageCount)) ?? 0
        self.ocrPageCount = (try? c.decode(Int.self, forKey: .ocrPageCount)) ?? 0
        self.chapters = (try? c.decode([BookChapter].self, forKey: .chapters)) ?? []
        self.settings = (try? c.decode(TypesettingSettings.self, forKey: .settings)) ?? TypesettingSettings()
        self.qualityIssues = (try? c.decode([QualityIssue].self, forKey: .qualityIssues)) ?? []
    }
}

// MARK: - Extraction Progress

struct ExtractionProgress {
    var currentPage: Int = 0
    var totalPages: Int = 0
    var stageDescription: String = "准备解析 PDF..."
    var ocrPagesProcessed: Int = 0

    var fraction: Double {
        guard totalPages > 0 else { return 0 }
        return min(1.0, Double(currentPage) / Double(totalPages))
    }
}
