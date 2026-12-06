import Foundation

enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case deepseek = "DeepSeek（推荐）"
    case gemini = "Google Gemini"
    case openaiCompatible = "其他 OpenAI 兼容接口"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .gemini: return "Gemini"
        case .openaiCompatible: return "AI"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openaiCompatible: return "https://api.openai.com/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .gemini: return "gemini-3.8-flash"
        case .openaiCompatible: return "gpt-4o-mini"
        }
    }

    var presetModels: [(id: String, label: String)] {
        switch self {
        case .deepseek:
            return [
                ("deepseek-chat", "deepseek-chat"),
                ("deepseek-reasoner", "deepseek-reasoner")
            ]
        case .gemini:
            return [
                ("gemini-3.8-flash", "gemini-3.8-flash"),
                ("gemini-3.8-pro", "gemini-3.8-pro")
            ]
        case .openaiCompatible:
            return [
                ("deepseek-chat", "deepseek-chat"),
                ("qwen-plus", "qwen-plus"),
                ("gpt-4o-mini", "gpt-4o-mini")
            ]
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .deepseek: return "输入 DeepSeek API Key (sk-...)"
        case .gemini: return "输入 Gemini API Key (AIza...)"
        case .openaiCompatible: return "输入 API Key (sk-...)"
        }
    }
}

enum OCRServiceType: String, CaseIterable, Identifiable, Codable {
    case baiduPaddleOCR = "百度 PaddleOCR（AI Studio）"
    case visionLLM = "AI 视觉大模型（OpenAI / Gemini）"

    var id: String { rawValue }
}

enum TextPolishTokenMode: String, CaseIterable, Identifiable, Codable {
    case minimalStructure = "极简结构模式（省约 85% Token，推荐）"
    case fullTextProofread = "全文校对模式（含逐段错字纠错）"

    var id: String { rawValue }
}

struct GeminiAPIConfig: Codable, Equatable {
    static let defaultBaseURL = AIProvider.deepseek.defaultBaseURL
    static let presetModels = AIProvider.deepseek.presetModels

    // Text Polish Model (Stage 2: DeepSeek / Gemini / OpenAI-compatible)
    var provider: AIProvider = .deepseek
    var apiKey: String = ""
    var baseURL: String = AIProvider.deepseek.defaultBaseURL
    var modelName: String = AIProvider.deepseek.defaultModel
    var bypassSystemProxy: Bool = false
    var concurrencyLimit: Int = 3
    var textPolishTokenMode: TextPolishTokenMode = .minimalStructure

    // Stage 1 OCR Service Selection (Default: Baidu PaddleOCR!)
    var ocrServiceType: OCRServiceType = .baiduPaddleOCR

    // Baidu AI Studio PaddleOCR Async API Config
    var paddleJobURL: String = PaddleOCRService.defaultJobURL
    var paddleToken: String = ""
    var paddleModel: String = "PaddleOCR-VL-1.6"
    var paddlePagesPerChunk: Int = 10
    var paddleJobConcurrency: Int = 1
    var paddleBypassSystemProxy: Bool = true

    // Optional Vision LLM OCR Config (Secondary)
    var visionProvider: AIProvider = .openaiCompatible
    var visionAPIKey: String = ""
    var visionBaseURL: String = "https://api.siliconflow.cn/v1"
    var visionModelName: String = "Qwen/Qwen2.5-VL-72B-Instruct"
    var visionBypassSystemProxy: Bool = false
    var visionConcurrencyLimit: Int = 3

    var enableAutoTOCSplitting: Bool = true
    var enableOCRCorrection: Bool = true
    var enableKaitiDetection: Bool = true
    var enableFootnoteExtraction: Bool = true
    var enableClutterRemoval: Bool = true

    private static let storageKey = "MoYunEPUB.AIAPIConfig.v2"

    enum CodingKeys: String, CodingKey {
        case provider, apiKey, baseURL, modelName, bypassSystemProxy, concurrencyLimit, textPolishTokenMode
        case ocrServiceType
        case paddleJobURL, paddleToken, paddleModel, paddlePagesPerChunk, paddleJobConcurrency, paddleBypassSystemProxy
        case visionProvider, visionAPIKey, visionBaseURL, visionModelName, visionBypassSystemProxy, visionConcurrencyLimit
        case enableAutoTOCSplitting, enableOCRCorrection, enableKaitiDetection, enableFootnoteExtraction, enableClutterRemoval
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = (try? c.decode(AIProvider.self, forKey: .provider)) ?? .deepseek
        self.apiKey = (try? c.decode(String.self, forKey: .apiKey)) ?? ""
        self.baseURL = (try? c.decode(String.self, forKey: .baseURL)) ?? self.provider.defaultBaseURL
        self.modelName = (try? c.decode(String.self, forKey: .modelName)) ?? self.provider.defaultModel
        self.bypassSystemProxy = (try? c.decode(Bool.self, forKey: .bypassSystemProxy)) ?? false
        self.concurrencyLimit = max(1, min(5, (try? c.decode(Int.self, forKey: .concurrencyLimit)) ?? 3))
        self.textPolishTokenMode = (try? c.decode(TextPolishTokenMode.self, forKey: .textPolishTokenMode)) ?? .minimalStructure

        self.ocrServiceType = (try? c.decode(OCRServiceType.self, forKey: .ocrServiceType)) ?? .baiduPaddleOCR
        self.paddleJobURL = (try? c.decode(String.self, forKey: .paddleJobURL)) ?? PaddleOCRService.defaultJobURL
        self.paddleToken = (try? c.decode(String.self, forKey: .paddleToken)) ?? ""
        self.paddleModel = (try? c.decode(String.self, forKey: .paddleModel)) ?? "PaddleOCR-VL-1.6"
        self.paddlePagesPerChunk = max(1, min(100, (try? c.decode(Int.self, forKey: .paddlePagesPerChunk)) ?? 10))
        self.paddleJobConcurrency = max(1, min(3, (try? c.decode(Int.self, forKey: .paddleJobConcurrency)) ?? 1))
        self.paddleBypassSystemProxy = (try? c.decode(Bool.self, forKey: .paddleBypassSystemProxy)) ?? true

        self.visionProvider = (try? c.decode(AIProvider.self, forKey: .visionProvider)) ?? .openaiCompatible
        self.visionAPIKey = (try? c.decode(String.self, forKey: .visionAPIKey)) ?? ""
        self.visionBaseURL = (try? c.decode(String.self, forKey: .visionBaseURL)) ?? "https://api.siliconflow.cn/v1"
        self.visionModelName = (try? c.decode(String.self, forKey: .visionModelName)) ?? "Qwen/Qwen2.5-VL-72B-Instruct"
        self.visionBypassSystemProxy = (try? c.decode(Bool.self, forKey: .visionBypassSystemProxy)) ?? false
        self.visionConcurrencyLimit = max(1, min(5, (try? c.decode(Int.self, forKey: .visionConcurrencyLimit)) ?? 3))

        self.enableAutoTOCSplitting = (try? c.decode(Bool.self, forKey: .enableAutoTOCSplitting)) ?? true
        self.enableOCRCorrection = (try? c.decode(Bool.self, forKey: .enableOCRCorrection)) ?? true
        self.enableKaitiDetection = (try? c.decode(Bool.self, forKey: .enableKaitiDetection)) ?? true
        self.enableFootnoteExtraction = (try? c.decode(Bool.self, forKey: .enableFootnoteExtraction)) ?? true
        self.enableClutterRemoval = (try? c.decode(Bool.self, forKey: .enableClutterRemoval)) ?? true
    }

    static func load() -> GeminiAPIConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(GeminiAPIConfig.self, from: data) else {
            return GeminiAPIConfig()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    mutating func switchProvider(to newProvider: AIProvider) {
        guard provider != newProvider else { return }
        provider = newProvider
        baseURL = newProvider.defaultBaseURL
        modelName = newProvider.defaultModel
    }

    mutating func switchVisionProvider(to newProvider: AIProvider) {
        guard visionProvider != newProvider else { return }
        visionProvider = newProvider
        if newProvider == .gemini {
            visionBaseURL = AIProvider.gemini.defaultBaseURL
            visionModelName = AIProvider.gemini.defaultModel
        } else {
            visionBaseURL = "https://api.siliconflow.cn/v1"
            visionModelName = "Qwen/Qwen2.5-VL-72B-Instruct"
        }
    }

    var hasTextKey: Bool { !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasPaddleToken: Bool { !paddleToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasVisionKey: Bool { !visionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var hasActiveOCRKey: Bool {
        ocrServiceType == .baiduPaddleOCR ? hasPaddleToken : hasVisionKey
    }

    var activeOCRDisplayName: String {
        ocrServiceType == .baiduPaddleOCR ? paddleModel : visionModelName
    }

    func buildVisionAPIConfig() -> GeminiAPIConfig {
        var copy = self
        copy.provider = visionProvider
        copy.apiKey = visionAPIKey
        copy.baseURL = visionBaseURL
        copy.modelName = visionModelName
        copy.bypassSystemProxy = visionBypassSystemProxy
        copy.concurrencyLimit = visionConcurrencyLimit
        return copy
    }

    var supportsVision: Bool {
        let m = modelName.lowercased()
        if provider == .gemini { return true }
        if provider == .deepseek { return m.contains("vl") || m.contains("vision") || m.contains("ocr") }
        if m.contains("deepseek-chat") || m.contains("deepseek-reasoner") { return false }
        return m.contains("vl") || m.contains("vision") || m.contains("ocr") || m.contains("4o") || m.contains("gemini") || m.contains("claude") || m.contains("glm-4v") || m.contains("gpt-5")
    }
}

/// 统一 AI 差异指令精修引擎（上下文隔离 + 零改写护栏 + 缓存预热 + 并发 + 断点续传）
enum GeminiAIService {

    enum ExecutionMode: String {
        case importOCR = "importOCR"
        case wholeBook = "wholeBook"
        case singleChapter = "singleChapter"
    }

    struct WholeBookRunResult {
        let chapters: [BookChapter]
        let kaitiTaggedCount: Int
        let footnoteCount: Int
        let clutterRemovedCount: Int
        let completedBatches: Int
        let totalBatches: Int
        let totalUsage: AITokenUsage
        let isComplete: Bool
        let interruptionError: Error?
        let qualityIssues: [QualityIssue]
    }

    struct SingleChapterRunResult {
        let blocks: [ContentBlock]
        let footnotes: [FootnoteItem]
        let kaitiTaggedCount: Int
        let footnoteCount: Int
        let clutterRemovedCount: Int
        let completedBatches: Int
        let totalBatches: Int
        let totalUsage: AITokenUsage
        let isComplete: Bool
        let interruptionError: Error?
        let qualityIssues: [QualityIssue]
    }

    enum AIError: LocalizedError {
        case missingAPIKey(String)
        case invalidURL
        case networkError(String, Int, String)
        case httpError(Int, String)
        case emptyResponse
        case invalidJSON(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .missingAPIKey(let provider):
                return "尚未配置 \(provider) API Key，请先在「API 设置」中填写。"
            case .invalidURL:
                return "API 地址格式无效，请检查 Base URL 设置。"
            case .networkError(let endpoint, let code, let detail):
                return "无法连接 AI 服务器（错误码 \(code)：\(detail)）。请求地址：\(endpoint)。已完成批次已自动保存，可点「断点续传」继续。"
            case .httpError(let code, let detail):
                return "AI 接口返回错误（HTTP \(code)）：\(detail)。已完成批次已自动保存，可点「断点续传」继续。"
            case .emptyResponse:
                return "AI 返回了空内容，请稍后重试。"
            case .invalidJSON(let sample):
                return "解析 AI 差异指令失败：\(sample.prefix(160))"
            case .cancelled:
                return "已暂停 AI 处理，已完成批次均已保存。"
            }
        }
    }

    // MARK: - API Payloads

    private struct OpenAIChatRequest: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        struct ResponseFormat: Encodable { let type: String }
        let model: String
        let messages: [Message]
        let temperature: Double?
        let response_format: ResponseFormat?
    }

    private struct OpenAIChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
            let prompt_cache_hit_tokens: Int?
            let prompt_cache_miss_tokens: Int?
            let prompt_tokens_details: PromptDetails?
            struct PromptDetails: Decodable { let cached_tokens: Int? }
        }
        struct ErrorBody: Decodable { let message: String? }
        let choices: [Choice]?
        let usage: Usage?
        let error: ErrorBody?
    }

    private struct OpenAIModelsResponse: Decodable {
        struct ModelItem: Decodable { let id: String }
        let data: [ModelItem]?
    }

    private struct GeminiGenerateRequest: Encodable {
        struct Content: Encodable {
            struct Part: Encodable { let text: String }
            let role: String
            let parts: [Part]
        }
        struct GenerationConfig: Encodable {
            let temperature: Double
            let responseMimeType: String?
        }
        let systemInstruction: Content?
        let contents: [Content]
        let generationConfig: GenerationConfig
    }

    private struct GeminiGenerateResponse: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { let text: String? }
                let parts: [Part]?
            }
            let content: Content?
        }
        struct UsageMetadata: Decodable {
            let promptTokenCount: Int?
            let candidatesTokenCount: Int?
            let cachedContentTokenCount: Int?
        }
        struct APIErrorBody: Decodable { let message: String? }
        let candidates: [Candidate]?
        let usageMetadata: UsageMetadata?
        let error: APIErrorBody?
    }

    private struct GeminiModelsListResponse: Decodable {
        struct ModelItem: Decodable {
            let name: String
            let supportedGenerationMethods: [String]?
        }
        let models: [ModelItem]?
    }

    // MARK: - 100% Static Byte-Identical Layered System Prompts (DeepSeek 64t Prefix Cache + Gemini Implicit Cache Ready)

    /// 固定 User 前缀与分隔符：保证 system + user 开头在全书所有批次和重试中 100% 字节级一致，动态文本仅出现在分隔符之后。
    static let fixedUserPrefix = "请严格按系统规则处理以下已本地清洗的段落，仅输出单个合法 JSON 对象，严禁复述原文。\n===CLEANED_OCR_BEGIN===\n"

    /// 精简静态 L2 学术排版要点（与 L0+L1 合计约 460–520 tokens，兼顾中英文拆章准确率与前缀缓存复用）。
    private static let compactAcademicRules = """
    【L2 中英文学术与专著排版精简规范（永不变化）】
    - delete：仅删孤立页眉/页脚/奇偶页交替跑马页眉（如全大写书名/作者名）、独立页码（数字或罗马数字）、扫描水印（超星/读秀/z-library）、印刷校样页脚（.indd 与时间戳）及书前带点线页码的印刷目录清单（含英文 CONTENTS 点线页码）；严禁误删正文、图注与落款。
    - merges：上段末尾无句末终结标点（。！？…!?）或存在未闭合引号/括号或英文连字符断词且下段为正文续写时合并；下段为标题/序号/注释开头时严禁合并。
    - chapters / headings：中文独立大章（序/前言/导论/第X卷编章讲/结语/后记/附录/参考文献）及英文独立大章（CHAPTER ONE/1/I、PART I/ONE、PREFACE、PROLOGUE、INTRODUCTION、EPILOGUE、AFTERWORD、ACKNOWLEDGMENTS、NOTES、APPENDIX、BIBLIOGRAPHY、INDEX）标 chapters(level 1)；若英文大章编号与副标题分成两行（如 [10] CHAPTER ONE 与 [11] HISTORY COMES KNOCKING），请合并为单章标题（在 chapters 中填写合并后 title 并删除副标题行）；章内「一、/（一）/1.1」或英文小节标 headings(level 2/3)。
    - quotes / letters：仅独立古籍/史料/文献长引文、原书楷/仿宋引段或英文独立缩进长引文标 quotes，明确含称谓祝颂的书信尺牍标 letters；带 [疑似楷/仿宋] 标记的段落请结合语境复核确认；严禁将前言首段标为书信或将单行落款日期标为引文。
    - footnotes：正文上标 [[fn:N]]/①/[1] 与注释段完整双向配对，严禁静默丢弃注释。
    """

    static func resolvedSystemPrompt(base: String, provider: AIProvider) -> String {
        base + "\n" + compactAcademicRules
    }

    static let importOCRDiffSystemPrompt = """
    【L0 身份与铁律】
    你是严格受限的中英文图书 OCR 校对与断句修复器。动态待处理内容位于 user 消息中 ===CLEANED_OCR_BEGIN=== 之后。
    - 仅对 <target_chunk> 内带编号段落（[1]、[2]...）输出差异指令，严禁复述或改动 <context_before> / <context_after>。
    - 仅做 OCR 错字修正与跨页/句中断段合并，严禁润色、压缩、改写句式，严禁增删任何虚词（特别是「的、地、得、了、着」）。
    【L1 输出规则与 JSON Schema】
    输出单个合法 JSON 对象（不得包含 Markdown 代码块外的任何说明）：
    1. "delete": [编号数组] -> 删除页眉、页脚、独立页码、超星/读秀水印、.indd 校样页脚、扫描乱码及书前印刷目录页清单（含英文 CONTENTS 点线页码）。
    2. "merges": [[前编号, 后编号, ...]] -> 合并因跨页或硬换行在句中错断为两段的连续编号（重点检查段末无句号、英文连字符断词或引号未闭合的相邻段）。
    3. "chapters": [{"id": 编号, "level": 1, "title": "可选合并后的完整章名"}] -> 仅在明确独立大章标题（第X卷/编/章/讲、序言、前言、导论、结语、后记、附录、参考文献、Chapter One/1/I、Part I/One、Preface、Prologue、Epilogue、Acknowledgments、Notes）处标记分章。
    4. "headings": [{"id": 编号, "level": 2}] -> 标记章内小节标题。
    5. "fixes": [{"id": 编号, "text": "修正后的完整文本"}] -> 仅对确有明显 OCR 错字的段落输出修正，严禁删减字数或吞掉「的」。
    Schema: {"delete":[],"merges":[],"chapters":[],"headings":[],"fixes":[]}
    """

    static let minimalStructureSystemPrompt = """
    【L0 身份与铁律】
    你是中英文学术书与专著 EPUB 极简结构标注器。动态待处理内容位于 user 消息中 ===CLEANED_OCR_BEGIN=== 之后。
    输入仅含筛选出的候选段（带原始编号 [n]），未列出的普通正文无需改动；严禁复述或改写任何原文，严禁输出脚注文本（脚注已由本地引擎 0 Token 完成配对）。
    【L1 输出规则与 JSON Schema（仅输出整数编号，绝不输出长文本）】
    仅输出单个合法 JSON 对象：
    1. "delete": [编号] -> 页眉、奇偶页交替跑马页眉、页脚、独立页码、水印、.indd 校样页脚、书前印刷目录清单（含英文 CONTENTS 点线页码）。
    2. "merges": [[前编号, 后编号, ...]] -> 若相邻候选段因跨页或硬换行在句中错断为两段（上段未完结、下段紧接续写），将其合并。
    3. "chapters": [{"id": 编号, "level": 1, "title": "若英文编号与副标题分行可填合并后标题"}] -> 独立大章标题（中文第X卷编章讲/序言/导论/结语/后记/附录/参考文献；英文 CHAPTER ONE/1/I、PART I/ONE、PREFACE、PROLOGUE、EPILOGUE、ACKNOWLEDGMENTS、NOTES 等）。
    4. "headings": [{"id": 编号, "level": 2}] -> 章内小节标题（level 2/3）。
    5. "quotes": [编号] -> 确属大段古籍/史料/英文长引文（严禁将落款日期误标为引文）。
    6. "letters": [编号] -> 确属书信/电文/尺牍（严禁将前言首段误标为书信）。
    7. "captions": [编号] -> 图注/表注。
    Schema: {"delete":[],"merges":[],"chapters":[],"headings":[],"quotes":[],"letters":[],"captions":[]}
    """

    /// 极简结构模式候选筛选器：仅提取标题/短行（兼容英文长章节标题）/疑似楷体引文书信/疑似跨页断段边界；
    /// 含 [[fn:N]] 的普通正文已由本地 FootnoteEngine 0 Token 处理，不再送给 DeepSeek，立省 50%+ 输入与 95%+ 输出 Token！
    static func buildMinimalStructurePrompt(for blocks: [ContentBlock]) -> (prompt: String, dynamicPayload: String, candidateCount: Int) {
        let epistolaryOrQuoteCues = [
            "敬启", "谨启", "顿首", "此致", "台鉴", "钧鉴", "手启", "拜启", "赐鉴",
            "书云", "史称", "奏曰", "诏曰", "曰：“", "云：“", "曰：「", "云：「", "按："
        ]
        var includedIndices = Set<Int>()
        var linesByIdx: [Int: String] = [:]

        func addCandidate(_ idx: Int, compact: Bool, tagPrefix: String = "") {
            guard idx >= 0 && idx < blocks.count else { return }
            let text = blocks[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            includedIndices.insert(idx)
            let id = idx + 1
            if compact && text.count > 90 {
                let head = String(text.prefix(45))
                let tail = String(text.suffix(30))
                linesByIdx[idx] = "[\(id)] \(tagPrefix)\(head)…\(tail)"
            } else {
                linesByIdx[idx] = "[\(id)] \(tagPrefix)\(text)"
            }
        }

        for (idx, blk) in blocks.enumerated() {
            let text = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let isHeadingOrCaption = (blk.kind == .heading1 || blk.kind == .heading2 || blk.kind == .heading3 || blk.kind == .caption)
            let asciiLetters = text.unicodeScalars.filter { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }.count
            let isPredominantlyLatin = asciiLetters > text.count / 2
            let isShortLine = isPredominantlyLatin ? (text.count <= 78) : (text.count <= 44)
            let isEnglishChapterOrTOC = PDFExtractionEngine.matchesLevel1Heading(text)
                || ClutterCleaner.isPrintedTOCDotLeader(text)
                || ClutterCleaner.isGalleyProofSlug(text)

            if isHeadingOrCaption || isShortLine || isEnglishChapterOrTOC {
                addCandidate(idx, compact: false)
                continue
            }

            // 高置信度已由本地识别确认的楷体/仿宋段直接 0 Token 跳过，不重复发给 DeepSeek
            let locallyConfirmedKaiti = blk.kind.isKaiti && (blk.autoTagNote == "原版楷/仿宋" || blk.autoTagNote == "本地识别楷/仿宋" || blk.autoTagNote == "版式楷体/仿宋")
            if !locallyConfirmedKaiti {
                let isGrayZoneKaiti = (blk.autoTagNote == "疑似楷/仿宋")
                let looksLikeQuoteOrLetter = blk.hasLayoutQuoteSignal
                    || blk.kind.isKaiti
                    || text.hasPrefix("“") || text.hasPrefix("「") || text.hasPrefix("『")
                    || epistolaryOrQuoteCues.contains(where: { text.contains($0) })

                if isGrayZoneKaiti {
                    // For gray-zone candidates, attach preceding paragraph's tail (~36 chars) and preserve up to 240 chars so DeepSeek sees exact lead-in & classical quote cues!
                    let leadIn: String = {
                        guard idx > 0 else { return "" }
                        let prev = blocks[idx - 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !prev.isEmpty else { return "" }
                        return "（前文引出：…\(String(prev.suffix(36)))）"
                    }()
                    let preview = text.count > 240 ? (String(text.prefix(170)) + "…" + String(text.suffix(50))) : text
                    includedIndices.insert(idx)
                    linesByIdx[idx] = "[\(idx + 1)] [疑似楷/仿宋]\(leadIn) \(preview)"
                } else if looksLikeQuoteOrLetter {
                    addCandidate(idx, compact: true)
                }
            }

            // Include suspicious cross-page / mid-sentence split boundary pairs so AI can also emit merges
            if idx + 1 < blocks.count && blk.kind == .paragraph && blocks[idx + 1].kind == .paragraph {
                let crossPage = (blocks[idx + 1].sourcePage > blk.sourcePage)
                let suspiciousBreak = TextFidelityEngine.shouldStitchParagraphs(prev: blk, next: blocks[idx + 1])
                if suspiciousBreak || (crossPage && text.last.map({ !"。！？…!?".contains($0) }) == true) {
                    if !includedIndices.contains(idx) { addCandidate(idx, compact: true) }
                    if !includedIndices.contains(idx + 1) { addCandidate(idx + 1, compact: true) }
                }
            }
        }

        guard !linesByIdx.isEmpty else { return ("", "", 0) }
        let orderedLines = linesByIdx.keys.sorted().compactMap { linesByIdx[$0] }
        let dynamicBody = "<target_chunk>\n" + orderedLines.joined(separator: "\n") + "\n</target_chunk>"
        return (fixedUserPrefix + dynamicBody, dynamicBody, orderedLines.count)
    }

    static let wholeBookDiffSystemPrompt = """
    【L0 身份与铁律】
    你是严格受限的中文学术书 OCR 校对与 EPUB 结构标注器。动态待处理内容位于 user 消息中 ===CLEANED_OCR_BEGIN=== 之后，由 <target_chunk> 及可选的 <context_before>、<context_after> 组成。
    - 仅对 <target_chunk> 内带编号段落（[1]、[2]...）输出差异指令，严禁复述或改动 <context_before> / <context_after>。
    - 仅做 OCR 错字修正、跨页/句中错断合并与结构标注，严禁润色、压缩、改写句式，严禁增删任何虚词（特别是「的、地、得、了、着」）。
    - 严禁将前言首段误标为书信，严禁将落款日期误标为引文。
    【L1 输出规则与 JSON Schema】
    输出单个合法 JSON 对象：
    1. "delete": [编号数组] -> 删除页眉、页脚、独立页码、水印、扫描乱码及书前印刷目录页清单。
    2. "merges": [[前编号, 后编号, ...]] -> 合并因跨页或硬换行在句中错断为两段的连续编号（重点检查段末无句号或引号未闭合的相邻段）。
    3. "chapters": [{"id": 编号, "level": 1}] -> 仅在独立章节标题（第X卷/编/章/讲、Chapter X、序言、前言、导论、结语、后记、附录、参考文献等）处分章。
    4. "headings": [{"id": 编号, "level": 2}] -> 标记章内小标题（level 2 或 3）。
    5. "quotes": [编号数组] -> 仅标记确属大段古籍/史料引文的段落。
    6. "letters": [编号数组] -> 仅标记确属书信/电文/尺牍的段落。
    7. "captions": [编号数组] -> 标记图注或表注。
    8. "fixes": [{"id": 编号, "text": "修正后的完整文本"}] -> 仅对确有明显 OCR 错字或需插入 [[fn:编号]] 的段落输出，严禁删减字数或吞掉「的」。
    9. "footnotes": [{"marker":"1","text":"完整注释正文","refBlockId":正文引用段编号,"sourceBlockId":原注释所在段编号}] -> 提取注释并双向配对，严禁静默丢弃注释。
    Schema: {"delete":[],"merges":[],"chapters":[],"headings":[],"quotes":[],"letters":[],"captions":[],"fixes":[],"footnotes":[]}
    """

    private static let singleChapterDiffSystemPrompt = """
    【L0 身份与铁律】
    你是严格受限的中文学术书 OCR 校对与 EPUB 结构标注器。动态待处理内容位于 user 消息中 ===CLEANED_OCR_BEGIN=== 之后，由 <target_chunk> 及可选的 <context_before>、<context_after> 组成。
    - 仅对 <target_chunk> 内带编号段落（[1]、[2]...）输出差异指令，严禁复述或改动 <context_before> / <context_after>。
    - 仅做 OCR 错字修正、跨页/句中错断合并与结构标注，严禁润色、压缩、改写句式，严禁增删任何虚词（特别是「的、地、得、了、着」）。
    【L1 输出规则与 JSON Schema】
    输出单个合法 JSON 对象：
    1. "delete": [编号数组] -> 删除页眉、页脚、独立页码、水印与扫描乱码。
    2. "merges": [[前编号, 后编号, ...]] -> 合并因跨页或硬换行在句中错断为两段的连续编号（重点检查段末无句号或引号未闭合的相邻段）。
    3. "headings": [{"id": 编号, "level": 2}] -> 标记章内小标题（level 2 或 3）。
    4. "quotes": [编号数组] -> 仅标记确属大段古籍/史料引文的段落。
    5. "letters": [编号数组] -> 仅标记确属书信/电文/尺牍的段落。
    6. "captions": [编号数组] -> 标记图注或表注。
    7. "fixes": [{"id": 编号, "text": "修正后的完整文本"}] -> 仅对确有明显 OCR 错字或需插入 [[fn:编号]] 的段落输出，严禁删减字数或吞掉「的」。
    8. "footnotes": [{"marker":"1","text":"完整注释正文","refBlockId":正文引用段编号,"sourceBlockId":原注释所在段编号}] -> 提取注释并双向配对。
    Schema: {"delete":[],"merges":[],"headings":[],"quotes":[],"letters":[],"captions":[],"fixes":[],"footnotes":[]}
    """

    // MARK: - Live Model Discovery & Connection Test

    static func fetchAvailableModels(config: GeminiAPIConfig) async throws -> [String] {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingAPIKey(config.provider.shortName) }
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmedBase.isEmpty ? config.provider.defaultBaseURL : trimmedBase

        switch config.provider {
        case .deepseek, .openaiCompatible:
            let urlString = "\(base)/models"
            guard let url = URL(string: urlString) else { throw AIError.invalidURL }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let rawText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                throw AIError.httpError(http.statusCode, String(rawText.prefix(200)))
            }
            let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
            return (decoded.data ?? []).map(\.id).sorted()

        case .gemini:
            let urlString = "\(base)/models?key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)"
            guard let url = URL(string: urlString) else { throw AIError.invalidURL }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let rawText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                throw AIError.httpError(http.statusCode, String(rawText.prefix(200)))
            }
            let decoded = try JSONDecoder().decode(GeminiModelsListResponse.self, from: data)
            return (decoded.models ?? [])
                .filter { ($0.supportedGenerationMethods ?? []).contains("generateContent") }
                .map { $0.name.replacingOccurrences(of: "models/", with: "") }
                .filter { $0.lowercased().contains("gemini") }
                .sorted(by: >)
        }
    }

    static func testConnection(config: GeminiAPIConfig) async throws -> String {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.missingAPIKey(config.provider.shortName) }
        let start = Date()
        let (reply, _) = try await callLLM(
            config: config,
            systemPrompt: "你是测试助手。",
            userPrompt: "请只回复 OK",
            expectJSON: false,
            timeoutSeconds: 25
        )
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return "连接成功（\(config.provider.shortName) / \(config.modelName)，\(ms) ms，返回：\(reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))）"
    }

    // MARK: - Concurrent Batch Coordinator Actor

    private actor BatchCoordinator {
        var checkpoint: AICheckpointState
        var totalUsage: AITokenUsage
        var firstError: Error? = nil

        init(checkpoint: AICheckpointState) {
            self.checkpoint = checkpoint
            self.totalUsage = AITokenUsage(
                promptTokens: checkpoint.totalPromptTokens,
                cacheHitTokens: checkpoint.totalCacheHitTokens,
                completionTokens: checkpoint.totalCompletionTokens
            )
        }

        func recordSuccess(batchIndex: Int, diff: BatchDiffResult, usage: AITokenUsage) -> AICheckpointState {
            checkpoint.completedBatches[batchIndex] = diff
            totalUsage.promptTokens += usage.promptTokens
            totalUsage.cacheHitTokens += usage.cacheHitTokens
            totalUsage.completionTokens += usage.completionTokens
            checkpoint.totalPromptTokens = totalUsage.promptTokens
            checkpoint.totalCacheHitTokens = totalUsage.cacheHitTokens
            checkpoint.totalCompletionTokens = totalUsage.completionTokens
            checkpoint.updatedAt = Date()
            AICheckpointStore.save(checkpoint)
            return checkpoint
        }

        func recordError(_ error: Error) {
            if firstError == nil { firstError = error }
        }

        func hasError() -> Bool { firstError != nil }

        func snapshot() -> (checkpoint: AICheckpointState, usage: AITokenUsage, error: Error?) {
            (checkpoint, totalUsage, firstError)
        }
    }

    // MARK: - Public Runners

    static func runWholeBookDiff(
        project: BookProject,
        mode: ExecutionMode,
        resumeCheckpoint: AICheckpointState?,
        config: GeminiAPIConfig,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async -> WholeBookRunResult {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            return WholeBookRunResult(
                chapters: project.chapters, kaitiTaggedCount: 0, footnoteCount: 0, clutterRemovedCount: 0,
                completedBatches: 0, totalBatches: 0, totalUsage: AITokenUsage(), isComplete: false,
                interruptionError: AIError.missingAPIKey(config.provider.shortName),
                qualityIssues: project.qualityIssues
            )
        }

        var allBlocks: [ContentBlock] = []
        var preExistingFootnotes: [FootnoteItem] = []
        for ch in project.chapters {
            if project.chapters.count > 1 {
                let t = ch.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && t != "全文正文" && t != project.title {
                    allBlocks.append(ContentBlock(kind: .heading1, text: t, sourcePage: ch.blocks.first?.sourcePage ?? 1))
                }
            }
            allBlocks.append(contentsOf: ch.blocks)
            preExistingFootnotes.append(contentsOf: ch.footnotes)
        }

        let segments = buildSafeSegments(from: allBlocks, maxCharsPerBatch: 3800)
        var textBatches: [(batchIdx: Int, blocks: [ContentBlock])] = []
        var bCounter = 0
        for seg in segments {
            if case .textBatch(let blks) = seg {
                bCounter += 1
                textBatches.append((bCounter, blks))
            }
        }

        let totalBatches = max(1, textBatches.count)
        let totalChars = allBlocks.reduce(0) { $0 + $1.text.count }
        let concurrency = max(1, min(5, config.concurrencyLimit))

        let initialCheckpoint: AICheckpointState
        if let existing = resumeCheckpoint,
           existing.projectID == project.id,
           existing.modeRaw == mode.rawValue,
           existing.totalBatches == totalBatches {
            initialCheckpoint = existing
        } else {
            initialCheckpoint = AICheckpointState(
                projectID: project.id,
                modeRaw: mode.rawValue,
                targetChapterID: nil,
                totalBatches: totalBatches,
                completedBatches: [:],
                totalPromptTokens: 0,
                totalCacheHitTokens: 0,
                totalCompletionTokens: 0,
                updatedAt: Date()
            )
        }

        let resumedCount = initialCheckpoint.completedBatches.count
        onEvent(.started(totalBatches: totalBatches, totalChars: totalChars, resumedCompleted: resumedCount, concurrency: concurrency))
        if resumedCount > 0 {
            onEvent(.info("断点续传：跳过已完成 \(resumedCount) 批，继续处理剩余 \(totalBatches - resumedCount) 批。"))
        }

        let pendingBatches = textBatches.filter { initialCheckpoint.completedBatches[$0.batchIdx] == nil }
        let coordinator = BatchCoordinator(checkpoint: initialCheckpoint)
        let sysPrompt = (mode == .importOCR) ? importOCRDiffSystemPrompt : wholeBookDiffSystemPrompt

        await executeBatchesWithWarmupAndConcurrency(
            allTextBatches: textBatches,
            pendingBatches: pendingBatches,
            totalBatches: totalBatches,
            systemPrompt: sysPrompt,
            concurrency: concurrency,
            config: config,
            coordinator: coordinator,
            onEvent: onEvent
        )

        let (finalCP, totalUsage, runError) = await coordinator.snapshot()
        let isComplete = (finalCP.completedBatches.count >= textBatches.count) && (runError == nil)

        let assembled = assembleWholeBook(
            segments: segments,
            completedDiffs: finalCP.completedBatches,
            mode: mode,
            bookTitle: project.title,
            providerShortName: config.provider.shortName,
            enableAutoTOC: (mode == .importOCR) || config.enableAutoTOCSplitting,
            preExistingFootnotes: preExistingFootnotes
        )

        let post = TextFidelityEngine.postProcessChapters(
            assembled.chapters.isEmpty ? project.chapters : assembled.chapters,
            existingIssues: assembled.fidelityIssues
        )

        if isComplete {
            AICheckpointStore.clear(for: project.id)
        } else {
            AICheckpointStore.save(finalCP)
        }

        return WholeBookRunResult(
            chapters: post.chapters,
            kaitiTaggedCount: assembled.kaitiCount,
            footnoteCount: post.chapters.reduce(0) { $0 + $1.footnotes.count },
            clutterRemovedCount: assembled.clutterCount,
            completedBatches: finalCP.completedBatches.count,
            totalBatches: textBatches.count,
            totalUsage: totalUsage,
            isComplete: isComplete,
            interruptionError: runError,
            qualityIssues: post.issues
        )
    }

    static func runSingleChapterDiff(
        projectID: UUID,
        chapter: BookChapter,
        resumeCheckpoint: AICheckpointState?,
        config: GeminiAPIConfig,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async -> SingleChapterRunResult {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            return SingleChapterRunResult(
                blocks: chapter.blocks, footnotes: chapter.footnotes,
                kaitiTaggedCount: 0, footnoteCount: chapter.footnotes.count, clutterRemovedCount: 0,
                completedBatches: 0, totalBatches: 0, totalUsage: AITokenUsage(), isComplete: false,
                interruptionError: AIError.missingAPIKey(config.provider.shortName),
                qualityIssues: []
            )
        }

        let segments = buildSafeSegments(from: chapter.blocks, maxCharsPerBatch: 3800)
        var textBatches: [(batchIdx: Int, blocks: [ContentBlock])] = []
        var bCounter = 0
        for seg in segments {
            if case .textBatch(let blks) = seg {
                bCounter += 1
                textBatches.append((bCounter, blks))
            }
        }

        let totalBatches = max(1, textBatches.count)
        let totalChars = chapter.blocks.reduce(0) { $0 + $1.text.count }
        let concurrency = max(1, min(5, config.concurrencyLimit))

        let initialCheckpoint: AICheckpointState
        if let existing = resumeCheckpoint,
           existing.projectID == projectID,
           existing.modeRaw == ExecutionMode.singleChapter.rawValue,
           existing.targetChapterID == chapter.id,
           existing.totalBatches == totalBatches {
            initialCheckpoint = existing
        } else {
            initialCheckpoint = AICheckpointState(
                projectID: projectID,
                modeRaw: ExecutionMode.singleChapter.rawValue,
                targetChapterID: chapter.id,
                totalBatches: totalBatches,
                completedBatches: [:],
                totalPromptTokens: 0,
                totalCacheHitTokens: 0,
                totalCompletionTokens: 0,
                updatedAt: Date()
            )
        }

        let resumedCount = initialCheckpoint.completedBatches.count
        onEvent(.started(totalBatches: totalBatches, totalChars: totalChars, resumedCompleted: resumedCount, concurrency: concurrency))

        let pendingBatches = textBatches.filter { initialCheckpoint.completedBatches[$0.batchIdx] == nil }
        let coordinator = BatchCoordinator(checkpoint: initialCheckpoint)

        await executeBatchesWithWarmupAndConcurrency(
            allTextBatches: textBatches,
            pendingBatches: pendingBatches,
            totalBatches: totalBatches,
            systemPrompt: singleChapterDiffSystemPrompt,
            concurrency: concurrency,
            config: config,
            coordinator: coordinator,
            onEvent: onEvent
        )

        let (finalCP, totalUsage, runError) = await coordinator.snapshot()
        let isComplete = (finalCP.completedBatches.count >= textBatches.count) && (runError == nil)

        var rawBlocks: [ContentBlock] = []
        var footnotePool: [String: String] = [:]
        var fidelityIssues: [QualityIssue] = []
        for fn in chapter.footnotes {
            footnotePool["orig_\(fn.marker)"] = fn.text
        }
        var clutterCount = 0
        var bIdx = 0

        for seg in segments {
            switch seg {
            case .anchor(let blk):
                rawBlocks.append(blk)
            case .textBatch(let origBlocks):
                bIdx += 1
                if let diff = finalCP.completedBatches[bIdx] {
                    let applied = applyBatchDiff(
                        originalBlocks: origBlocks,
                        diff: diff,
                        batchIndex: bIdx,
                        mode: .singleChapter,
                        providerShortName: config.provider.shortName
                    )
                    rawBlocks.append(contentsOf: applied.blocks)
                    for (k, v) in applied.footnotes { footnotePool[k] = v }
                    clutterCount += applied.deletedCount
                    fidelityIssues.append(contentsOf: applied.fidelityIssues)
                } else {
                    rawBlocks.append(contentsOf: origBlocks)
                }
            }
        }

        let (renumberedBlocks, renumberedFootnotes) = renumberChapterFootnotes(blocks: rawBlocks, footnotePool: footnotePool)
        var tempCh = chapter
        tempCh.blocks = renumberedBlocks
        tempCh.footnotes = renumberedFootnotes
        let post = TextFidelityEngine.postProcessChapters([tempCh], existingIssues: fidelityIssues)
        let finalCh = post.chapters.first ?? tempCh
        let kaitiCount = finalCh.blocks.filter(\.kind.isKaiti).count

        if isComplete {
            AICheckpointStore.clear(for: projectID)
        } else {
            AICheckpointStore.save(finalCP)
        }

        return SingleChapterRunResult(
            blocks: finalCh.blocks,
            footnotes: finalCh.footnotes,
            kaitiTaggedCount: kaitiCount,
            footnoteCount: finalCh.footnotes.count,
            clutterRemovedCount: clutterCount,
            completedBatches: finalCP.completedBatches.count,
            totalBatches: textBatches.count,
            totalUsage: totalUsage,
            isComplete: isComplete,
            interruptionError: runError,
            qualityIssues: post.issues
        )
    }

    // MARK: - Context-Isolated Prompt Builder (Fixed Prefix + Delimiter First, Dynamic Content Strictly After)

    static func buildContextIsolatedUserPrompt(
        blocks: [ContentBlock],
        contextBefore: String?,
        contextAfter: String?
    ) -> String {
        var parts: [String] = []
        let targetLines = blocks.enumerated().map { "[\($0 + 1)] \(TextFidelityEngine.deterministicCleanOCRText($1.text))" }.joined(separator: "\n")
        parts.append("<target_chunk>\n\(targetLines)\n</target_chunk>")
        if let before = contextBefore?.trimmingCharacters(in: .whitespacesAndNewlines), !before.isEmpty {
            parts.append("<context_before>\n\(before)\n</context_before>")
        }
        if let after = contextAfter?.trimmingCharacters(in: .whitespacesAndNewlines), !after.isEmpty {
            parts.append("<context_after>\n\(after)\n</context_after>")
        }
        return fixedUserPrefix + parts.joined(separator: "\n\n")
    }

    // MARK: - Cache Warm-Up + Bounded Concurrency Executor

    private static func executeBatchesWithWarmupAndConcurrency(
        allTextBatches: [(batchIdx: Int, blocks: [ContentBlock])],
        pendingBatches: [(batchIdx: Int, blocks: [ContentBlock])],
        totalBatches: Int,
        systemPrompt: String,
        concurrency: Int,
        config: GeminiAPIConfig,
        coordinator: BatchCoordinator,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async {
        guard !pendingBatches.isEmpty else { return }

        let batchByIdx = Dictionary(uniqueKeysWithValues: allTextBatches.map { ($0.batchIdx, $0.blocks) })

        func contextPair(for batchIdx: Int) -> (before: String?, after: String?) {
            let prev = batchByIdx[batchIdx - 1]?.suffix(1).map(\.text).joined(separator: "\n")
            let next = batchByIdx[batchIdx + 1]?.prefix(1).map(\.text).joined(separator: "\n")
            return (prev, next)
        }

        // Step 1: Warm up KV prefix cache with Batch 1 solo
        let firstBatch = pendingBatches[0]
        let firstCtx = contextPair(for: firstBatch.batchIdx)
        await runOneBatch(
            batchIdx: firstBatch.batchIdx,
            blocks: firstBatch.blocks,
            contextBefore: firstCtx.before,
            contextAfter: firstCtx.after,
            totalBatches: totalBatches,
            systemPrompt: systemPrompt,
            isWarmup: true,
            config: config,
            coordinator: coordinator,
            onEvent: onEvent
        )

        if await coordinator.hasError() || Task.isCancelled { return }

        let rest = Array(pendingBatches.dropFirst())
        guard !rest.isEmpty else { return }

        if concurrency == 1 {
            for item in rest {
                if await coordinator.hasError() || Task.isCancelled { break }
                let ctx = contextPair(for: item.batchIdx)
                await runOneBatch(
                    batchIdx: item.batchIdx,
                    blocks: item.blocks,
                    contextBefore: ctx.before,
                    contextAfter: ctx.after,
                    totalBatches: totalBatches,
                    systemPrompt: systemPrompt,
                    isWarmup: false,
                    config: config,
                    coordinator: coordinator,
                    onEvent: onEvent
                )
            }
            return
        }

        onEvent(.info("首批缓存预热完毕，启动 \(concurrency) 路并发加速剩余 \(rest.count) 批..."))
        await withTaskGroup(of: Void.self) { group in
            var nextIdx = 0
            let initialLaunch = min(concurrency, rest.count)
            for _ in 0..<initialLaunch {
                let item = rest[nextIdx]
                let ctx = contextPair(for: item.batchIdx)
                nextIdx += 1
                group.addTask {
                    await runOneBatch(
                        batchIdx: item.batchIdx,
                        blocks: item.blocks,
                        contextBefore: ctx.before,
                        contextAfter: ctx.after,
                        totalBatches: totalBatches,
                        systemPrompt: systemPrompt,
                        isWarmup: false,
                        config: config,
                        coordinator: coordinator,
                        onEvent: onEvent
                    )
                }
            }

            while await group.next() != nil {
                if await coordinator.hasError() || Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIdx < rest.count {
                    let item = rest[nextIdx]
                    let ctx = contextPair(for: item.batchIdx)
                    nextIdx += 1
                    group.addTask {
                        await runOneBatch(
                            batchIdx: item.batchIdx,
                            blocks: item.blocks,
                            contextBefore: ctx.before,
                            contextAfter: ctx.after,
                            totalBatches: totalBatches,
                            systemPrompt: systemPrompt,
                            isWarmup: false,
                            config: config,
                            coordinator: coordinator,
                            onEvent: onEvent
                        )
                    }
                }
            }
        }
    }

    private static func runOneBatch(
        batchIdx: Int,
        blocks: [ContentBlock],
        contextBefore: String?,
        contextAfter: String?,
        totalBatches: Int,
        systemPrompt: String,
        isWarmup: Bool,
        config: GeminiAPIConfig,
        coordinator: BatchCoordinator,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async {
        if Task.isCancelled { return }
        if await coordinator.hasError() { return }

        let batchChars = blocks.reduce(0) { $0 + $1.text.count }
        let minP = blocks.map(\.sourcePage).min() ?? 1
        let maxP = blocks.map(\.sourcePage).max() ?? minP
        let pageRange = minP == maxP ? "P.\(minP)" : "P.\(minP)–P.\(maxP)"

        onEvent(.batchSending(batchIndex: batchIdx, totalBatches: totalBatches, pageRange: pageRange, charCount: batchChars, isWarmup: isWarmup))
        let start = Date()

        let resolvedSys = resolvedSystemPrompt(base: systemPrompt, provider: config.provider)
        let userPrompt = buildContextIsolatedUserPrompt(blocks: blocks, contextBefore: contextBefore, contextAfter: contextAfter)

        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            if Task.isCancelled {
                await coordinator.recordError(AIError.cancelled)
                return
            }
            do {
                let (rawJSON, usage) = try await callLLM(
                    config: config,
                    systemPrompt: resolvedSys,
                    userPrompt: userPrompt,
                    expectJSON: true,
                    timeoutSeconds: 240
                )
                let diff = try parseDiffJSON(rawJSON)
                _ = await coordinator.recordSuccess(batchIndex: batchIdx, diff: diff, usage: usage)

                let duration = Date().timeIntervalSince(start)
                let chTitles = diff.chapters.compactMap { mark -> String? in
                    if let t = mark.title, !t.isEmpty { return TextFidelityEngine.cleanHeading(t).cleaned }
                    let idx = mark.id - 1
                    return (idx >= 0 && idx < blocks.count) ? TextFidelityEngine.cleanHeading(blocks[idx].text).cleaned : nil
                }

                onEvent(.batchSucceeded(
                    batchIndex: batchIdx,
                    totalBatches: totalBatches,
                    durationSec: duration,
                    addedChars: batchChars,
                    newChapters: diff.chapters.count,
                    removedClutter: diff.delete.count,
                    kaitiAdded: diff.quotes.count + diff.letters.count,
                    footnotesAdded: diff.footnotes.count,
                    fixesApplied: diff.fixes.count,
                    mergesApplied: diff.merges.count,
                    chapterTitles: chTitles,
                    usage: usage
                ))
                return
            } catch AIError.cancelled {
                await coordinator.recordError(AIError.cancelled)
                return
            } catch {
                let isRetryable: Bool = {
                    switch error {
                    case AIError.networkError(_, let code, _):
                        return code == -1001 || code == -1005
                    case AIError.httpError(let status, _):
                        return status == 429 || (500...599).contains(status)
                    case AIError.invalidJSON, AIError.emptyResponse:
                        return true
                    default:
                        return false
                    }
                }()

                if isRetryable && attempt < maxAttempts {
                    let backoffSec = UInt64(attempt * 3)
                    onEvent(.batchRetrying(batchIndex: batchIdx, attempt: attempt, reason: "\(error.localizedDescription)（\(backoffSec)s 后重试）"))
                    try? await Task.sleep(nanoseconds: backoffSec * 1_000_000_000)
                    continue
                }

                await coordinator.recordError(error)
                return
            }
        }
    }

    // MARK: - Deterministic Local Diff/Patch Applicator (With Char-Level Diff Gate & Layout Style Gate!)

    struct AppliedBatchOutput {
        let blocks: [ContentBlock]
        let chapterSplitIndices: [Int: Int]
        let footnotes: [String: String]
        let deletedCount: Int
        let fidelityIssues: [QualityIssue]
    }

    static func applyBatchDiff(
        originalBlocks: [ContentBlock],
        diff: BatchDiffResult,
        batchIndex: Int,
        mode: ExecutionMode,
        providerShortName: String
    ) -> AppliedBatchOutput {
        var working = originalBlocks
        var deletedSet = Set(diff.delete.map { $0 - 1 })
        var footnotes: [String: String] = [:]
        var fidelityIssues: [QualityIssue] = []

        // 1. Apply OCR text fixes WITH Zero-Rewrite Character-Level Diff Guardrail!
        for fix in diff.fixes {
            let idx = fix.id - 1
            let cleaned = fix.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard idx >= 0 && idx < working.count && !cleaned.isEmpty else { continue }

            let check = TextFidelityEngine.validateTextFix(original: working[idx].text, proposed: cleaned)
            if check.accepted {
                working[idx].text = cleaned
                working[idx].autoTagNote = "\(providerShortName) 校对"
            } else {
                // Reject hallucinated shrinkage / "的" deletion, preserve original OCR text, log to QC checklist!
                working[idx].autoTagNote = "保真护栏已拦截改写"
                fidelityIssues.append(QualityIssue(
                    category: .fidelityBlocked,
                    chapterID: nil,
                    blockID: working[idx].id,
                    chapterTitle: "第 \(batchIndex) 批",
                    page: working[idx].sourcePage,
                    summary: check.reason ?? "拦截疑似改写，已保留 OCR 原文",
                    detail: "原文：\(working[idx].text.prefix(60))…"
                ))
            }
        }

        // 2. Mark headings, layout-gated Kaiti quotes & letters, captions
        for h in diff.headings {
            let idx = h.id - 1
            if idx >= 0 && idx < working.count {
                working[idx].kind = (h.level <= 2) ? .heading2 : .heading3
                working[idx].text = TextFidelityEngine.cleanHeading(working[idx].text).cleaned
            }
        }
        if mode != .importOCR {
            for q in diff.quotes {
                let idx = q - 1
                if idx >= 0 && idx < working.count,
                   TextFidelityEngine.shouldAllowKaitiStyle(block: working[idx], aiKind: .kaitiQuote, isFirstParagraphOfChapter: idx == 0) {
                    working[idx].kind = .kaitiQuote
                    working[idx].autoTagNote = "\(providerShortName) 标楷引"
                }
            }
            for l in diff.letters {
                let idx = l - 1
                if idx >= 0 && idx < working.count,
                   TextFidelityEngine.shouldAllowKaitiStyle(block: working[idx], aiKind: .kaitiLetter, isFirstParagraphOfChapter: idx == 0) {
                    working[idx].kind = .kaitiLetter
                    working[idx].autoTagNote = "\(providerShortName) 标楷信"
                }
            }
            for c in diff.captions {
                let idx = c - 1
                if idx >= 0 && idx < working.count {
                    working[idx].kind = .caption
                }
            }
            // Clear stale "疑似楷/仿宋" tag on any paragraph that DeepSeek did NOT confirm as quote/letter
            for idx in working.indices where working[idx].kind == .paragraph && working[idx].autoTagNote == "疑似楷/仿宋" {
                working[idx].autoTagNote = nil
                working[idx].hasLayoutQuoteSignal = false
            }
        }

        // 3. Apply footnotes (never silently drop footnotes, and avoid blindly dumping missing anchors to paragraph ends!)
        if mode != .importOCR {
            for fn in diff.footnotes {
                let m = fn.marker.trimmingCharacters(in: .whitespacesAndNewlines)
                let t = fn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !m.isEmpty && !t.isEmpty else { continue }
                let nsKey = "b\(batchIndex)_\(m)"
                footnotes[nsKey] = t
                if let srcID = fn.sourceBlockId {
                    deletedSet.insert(srcID - 1)
                }
                if let refID = fn.refBlockId {
                    let rIdx = refID - 1
                    if rIdx >= 0 && rIdx < working.count {
                        let rawToken = "[[fn:\(m)]]"
                        let pageToken = "[[fn:p\(working[rIdx].sourcePage)_\(m)]]"
                        let nsToken = "[[fn:\(nsKey)]]"
                        if working[rIdx].text.contains(pageToken) {
                            working[rIdx].text = working[rIdx].text.replacingOccurrences(of: pageToken, with: nsToken)
                        } else if working[rIdx].text.contains(rawToken) {
                            working[rIdx].text = working[rIdx].text.replacingOccurrences(of: rawToken, with: nsToken)
                        }
                        // If neither token exists in working[rIdx].text, leave unanchored so FootnoteEngine.locateMissingAnchorsWithAI
                        // can insert it at the exact phrase/sentence rather than blindly appending to paragraph end!
                    }
                }
            }
        }

        // 4. Mark chapters (clean reduplicated titles & normalize dots!)
        var chapterMarkByOrigIdx: [Int: (level: Int, title: String?)] = [:]
        for ch in diff.chapters {
            let idx = ch.id - 1
            if idx >= 0 && idx < working.count {
                chapterMarkByOrigIdx[idx] = (max(1, min(3, ch.level)), ch.title)
                working[idx].kind = .heading1
                if let customTitle = ch.title?.trimmingCharacters(in: .whitespacesAndNewlines), !customTitle.isEmpty {
                    working[idx].text = TextFidelityEngine.cleanHeading(customTitle).cleaned
                } else {
                    working[idx].text = TextFidelityEngine.cleanHeading(working[idx].text).cleaned
                }
            }
        }

        // 5. Apply merges
        for group in diff.merges where group.count >= 2 {
            let sortedIndices = group.map { $0 - 1 }.filter { $0 >= 0 && $0 < working.count && !deletedSet.contains($0) }
            guard let firstIdx = sortedIndices.first, sortedIndices.count >= 2 else { continue }
            var combined = working[firstIdx].text
            for followIdx in sortedIndices.dropFirst() {
                combined = PDFExtractionEngine.joinLineTexts(combined, working[followIdx].text)
                deletedSet.insert(followIdx)
            }
            working[firstIdx].text = combined
        }

        // 6. Emit surviving blocks
        var resultBlocks: [ContentBlock] = []
        var splitPositions: [Int: Int] = [:]

        for (origIdx, block) in working.enumerated() {
            if deletedSet.contains(origIdx) { continue }
            let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty && block.kind != .image && block.kind != .table && block.kind != .divider { continue }

            var finalBlock = block
            if mode != .importOCR {
                finalBlock.text = namespaceRawFootnoteTokens(finalBlock.text, batchIdx: batchIndex, validBatchKeys: Set(footnotes.keys))
            }
            if let chMark = chapterMarkByOrigIdx[origIdx] {
                splitPositions[resultBlocks.count] = chMark.level
            }
            resultBlocks.append(finalBlock)
        }

        return AppliedBatchOutput(
            blocks: resultBlocks,
            chapterSplitIndices: splitPositions,
            footnotes: footnotes,
            deletedCount: diff.delete.count,
            fidelityIssues: fidelityIssues
        )
    }

    private static func assembleWholeBook(
        segments: [BatchSegment],
        completedDiffs: [Int: BatchDiffResult],
        mode: ExecutionMode,
        bookTitle: String,
        providerShortName: String,
        enableAutoTOC: Bool,
        preExistingFootnotes: [FootnoteItem]
    ) -> (chapters: [BookChapter], kaitiCount: Int, footnoteCount: Int, clutterCount: Int, fidelityIssues: [QualityIssue]) {
        var chapters: [BookChapter] = []
        var currentTitle = "前言 / 卷首"
        var currentLevel = 1
        var currentBlocks: [ContentBlock] = []
        var currentFootnotePool: [String: String] = [:]
        var totalKaiti = 0
        var totalClutter = 0
        var fidelityIssues: [QualityIssue] = []
        var bIdx = 0

        func flushChapter() {
            guard !currentBlocks.isEmpty || !currentFootnotePool.isEmpty else { return }
            let (normBlocks, normFns) = renumberChapterFootnotes(blocks: currentBlocks, footnotePool: currentFootnotePool)
            chapters.append(BookChapter(title: currentTitle, level: currentLevel, blocks: normBlocks, footnotes: normFns))
            currentBlocks = []
            currentFootnotePool = [:]
        }

        for seg in segments {
            switch seg {
            case .anchor(let blk):
                currentBlocks.append(blk)
            case .textBatch(let origBlocks):
                bIdx += 1
                if let diff = completedDiffs[bIdx] {
                    let applied = applyBatchDiff(
                        originalBlocks: origBlocks,
                        diff: diff,
                        batchIndex: bIdx,
                        mode: mode,
                        providerShortName: providerShortName
                    )
                    totalClutter += applied.deletedCount
                    fidelityIssues.append(contentsOf: applied.fidelityIssues)
                    var usedKeys: Set<String> = []
                    for (localIdx, blk) in applied.blocks.enumerated() {
                        if enableAutoTOC, let chLvl = applied.chapterSplitIndices[localIdx] {
                            flushChapter()
                            currentTitle = blk.text
                            currentLevel = chLvl
                        } else {
                            if blk.kind.isKaiti { totalKaiti += 1 }
                            for k in extractFootnoteTokens(blk.text) {
                                if let fnText = applied.footnotes[k] {
                                    currentFootnotePool[k] = fnText
                                    usedKeys.insert(k)
                                }
                            }
                            currentBlocks.append(blk)
                        }
                    }
                    for (k, fnText) in applied.footnotes where !usedKeys.contains(k) {
                        currentFootnotePool[k] = fnText
                    }
                } else {
                    currentBlocks.append(contentsOf: origBlocks)
                }
            }
        }
        flushChapter()

        if chapters.count == 1 && chapters[0].title == "前言 / 卷首" {
            chapters[0].title = bookTitle.isEmpty ? "全文正文" : bookTitle
        }
        let totalFn = chapters.reduce(0) { $0 + $1.footnotes.count }
        if totalFn == 0 && !preExistingFootnotes.isEmpty && !chapters.isEmpty {
            chapters[0].footnotes = preExistingFootnotes
        }

        return (chapters, totalKaiti, chapters.reduce(0) { $0 + $1.footnotes.count }, totalClutter, fidelityIssues)
    }

    // MARK: - Segmentation Helpers

    private enum BatchSegment {
        case anchor(ContentBlock)
        case textBatch([ContentBlock])
    }

    private static func buildSafeSegments(from blocks: [ContentBlock], maxCharsPerBatch: Int) -> [BatchSegment] {
        var segments: [BatchSegment] = []
        var currentGroup: [ContentBlock] = []
        var currentChars = 0

        func flush() {
            if !currentGroup.isEmpty {
                segments.append(.textBatch(currentGroup))
                currentGroup = []
                currentChars = 0
            }
        }

        for block in blocks {
            if block.kind == .image || block.kind == .table || block.kind == .divider {
                flush()
                segments.append(.anchor(block))
                continue
            }
            let subBlocks = splitOversizedBlock(block, maxChars: maxCharsPerBatch)
            for sub in subBlocks {
                let len = sub.text.count
                if currentChars > 0 && (currentChars + len > maxCharsPerBatch || currentGroup.count >= 45) {
                    flush()
                }
                currentGroup.append(sub)
                currentChars += len
            }
        }
        flush()
        return segments
    }

    private static func splitOversizedBlock(_ block: ContentBlock, maxChars: Int) -> [ContentBlock] {
        guard block.text.count > maxChars else { return [block] }
        var pieces: [ContentBlock] = []
        var remaining = block.text
        let sentenceStops: Set<Character> = ["。", "！", "？", "\n", ".", "!", "?"]

        while remaining.count > maxChars {
            let limitIdx = remaining.index(remaining.startIndex, offsetBy: maxChars)
            let window = remaining[..<limitIdx]
            let splitIdx: String.Index = window.lastIndex(where: { sentenceStops.contains($0) }).map { remaining.index(after: $0) } ?? limitIdx
            let head = String(remaining[..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                pieces.append(ContentBlock(kind: block.kind, text: head, sourcePage: block.sourcePage, isFromOCR: block.isFromOCR, hasLayoutQuoteSignal: block.hasLayoutQuoteSignal))
            }
            remaining = String(remaining[splitIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !remaining.isEmpty {
            pieces.append(ContentBlock(kind: block.kind, text: remaining, sourcePage: block.sourcePage, isFromOCR: block.isFromOCR, hasLayoutQuoteSignal: block.hasLayoutQuoteSignal))
        }
        return pieces
    }

    // MARK: - Footnote Renumbering

    private static func namespaceRawFootnoteTokens(_ text: String, batchIdx: Int, validBatchKeys: Set<String>) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else { return text }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        var mutable = text
        for m in matches {
            guard let rFull = Range(m.range, in: mutable),
                  let rMarker = Range(m.range(at: 1), in: mutable) else { continue }
            let raw = String(mutable[rMarker])
            if raw.hasPrefix("b") && raw.contains("_") { continue }
            let candidate = "b\(batchIdx)_\(raw)"
            if validBatchKeys.contains(candidate) {
                mutable.replaceSubrange(rFull, with: "[[fn:\(candidate)]]")
            }
        }
        return mutable
    }

    private static func extractFootnoteTokens(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            Range(m.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    static func renumberChapterFootnotes(
        blocks: [ContentBlock],
        footnotePool: [String: String]
    ) -> ([ContentBlock], [FootnoteItem]) {
        var keyToNewNum: [String: String] = [:]
        var orderedFootnotes: [FootnoteItem] = []
        var nextNum = 1
        var updatedBlocks = blocks
        let regex = try? NSRegularExpression(pattern: #"\[\[fn:([^\]]+)\]\]"#)

        for i in updatedBlocks.indices {
            let text = updatedBlocks[i].text
            guard let rx = regex else { continue }
            let matches = rx.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if matches.isEmpty { continue }

            for m in matches {
                if let r = Range(m.range(at: 1), in: text) {
                    let key = String(text[r])
                    if keyToNewNum[key] == nil, let fnText = footnotePool[key] {
                        let newMarker = "\(nextNum)"
                        nextNum += 1
                        keyToNewNum[key] = newMarker
                        orderedFootnotes.append(FootnoteItem(marker: newMarker, text: fnText))
                    }
                }
            }

            var rewritten = text
            for m in matches.reversed() {
                guard let rFull = Range(m.range, in: rewritten),
                      let rKey = Range(m.range(at: 1), in: rewritten) else { continue }
                let key = String(rewritten[rKey])
                if let newMarker = keyToNewNum[key] {
                    rewritten.replaceSubrange(rFull, with: "[[fn:\(newMarker)]]")
                } else {
                    let cleaned = key.replacingOccurrences(of: #"^(?:b\d+_|orig_)"#, with: "", options: .regularExpression)
                    rewritten.replaceSubrange(rFull, with: "[[fn:\(cleaned)]]")
                }
            }
            updatedBlocks[i].text = rewritten
        }

        // Preserve any unmatched footnotes (NEVER silently delete them!)
        for (key, fnText) in footnotePool.sorted(by: { $0.key < $1.key }) where keyToNewNum[key] == nil {
            let newMarker = "\(nextNum)"
            nextNum += 1
            orderedFootnotes.append(FootnoteItem(marker: newMarker, text: fnText))
        }

        return (updatedBlocks, orderedFootnotes)
    }

    // MARK: - Unified LLM Router

    static func callLLM(
        config: GeminiAPIConfig,
        systemPrompt: String?,
        userPrompt: String,
        expectJSON: Bool,
        timeoutSeconds: TimeInterval
    ) async throws -> (String, AITokenUsage) {
        switch config.provider {
        case .deepseek, .openaiCompatible:
            return try await callOpenAICompatible(
                config: config, systemPrompt: systemPrompt, userPrompt: userPrompt,
                expectJSON: expectJSON, timeoutSeconds: timeoutSeconds
            )
        case .gemini:
            return try await callGeminiNative(
                config: config, systemPrompt: systemPrompt, userPrompt: userPrompt,
                expectJSON: expectJSON, timeoutSeconds: timeoutSeconds
            )
        }
    }

    private static func callOpenAICompatible(
        config: GeminiAPIConfig,
        systemPrompt: String?,
        userPrompt: String,
        expectJSON: Bool,
        timeoutSeconds: TimeInterval
    ) async throws -> (String, AITokenUsage) {
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmedBase.isEmpty ? config.provider.defaultBaseURL : trimmedBase
        let endpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpoint) else { throw AIError.invalidURL }

        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let isReasoner = model.lowercased().contains("reasoner")

        var msgs: [OpenAIChatRequest.Message] = []
        if let sys = systemPrompt, !sys.isEmpty {
            msgs.append(.init(role: "system", content: sys))
        }
        msgs.append(.init(role: "user", content: userPrompt))

        let payload = OpenAIChatRequest(
            model: model,
            messages: msgs,
            temperature: isReasoner ? nil : 0.1,
            response_format: (expectJSON && !isReasoner) ? .init(type: "json_object") : nil
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let stableEncoder = JSONEncoder()
        stableEncoder.outputFormatting = [.sortedKeys]
        req.httpBody = try stableEncoder.encode(payload)

        let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let apiErr = (try? JSONDecoder().decode(OpenAIChatResponse.self, from: data))?.error?.message
            let rawText = apiErr ?? String(data: data, encoding: .utf8) ?? "未知网络错误"
            throw AIError.httpError(http.statusCode, String(rawText.prefix(260)))
        }

        let decoded = try JSONDecoder().decode(OpenAIChatResponse.self, from: data)
        guard let content = decoded.choices?.first?.message?.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.emptyResponse
        }

        let cacheHit = decoded.usage?.prompt_cache_hit_tokens
            ?? decoded.usage?.prompt_tokens_details?.cached_tokens
            ?? 0
        let cacheMiss = decoded.usage?.prompt_cache_miss_tokens ?? 0
        let promptTokens = decoded.usage?.prompt_tokens ?? (cacheHit + cacheMiss)
        let usage = AITokenUsage(
            promptTokens: promptTokens,
            cacheHitTokens: cacheHit,
            completionTokens: decoded.usage?.completion_tokens ?? 0
        )
        return (content, usage)
    }

    private static func callGeminiNative(
        config: GeminiAPIConfig,
        systemPrompt: String?,
        userPrompt: String,
        expectJSON: Bool,
        timeoutSeconds: TimeInterval
    ) async throws -> (String, AITokenUsage) {
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmedBase.isEmpty ? AIProvider.gemini.defaultBaseURL : trimmedBase
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let urlString = "\(base)/models/\(model):generateContent?key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)"
        guard let url = URL(string: urlString) else { throw AIError.invalidURL }

        let sysContent = systemPrompt.map { GeminiGenerateRequest.Content(role: "user", parts: [.init(text: $0)]) }
        let body = GeminiGenerateRequest(
            systemInstruction: sysContent,
            contents: [.init(role: "user", parts: [.init(text: userPrompt)])],
            generationConfig: .init(temperature: 0.1, responseMimeType: expectJSON ? "application/json" : nil)
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let apiErr = (try? JSONDecoder().decode(GeminiGenerateResponse.self, from: data))?.error?.message
            let rawText = apiErr ?? String(data: data, encoding: .utf8) ?? "未知网络错误"
            throw AIError.httpError(http.statusCode, String(rawText.prefix(260)))
        }

        let decoded = try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
        guard let text = decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.emptyResponse
        }

        let usage = AITokenUsage(
            promptTokens: decoded.usageMetadata?.promptTokenCount ?? 0,
            cacheHitTokens: decoded.usageMetadata?.cachedContentTokenCount ?? 0,
            completionTokens: decoded.usageMetadata?.candidatesTokenCount ?? 0
        )
        return (text, usage)
    }

    // MARK: - Smart Network Sessions

    private static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 1800
        return URLSession(configuration: cfg)
    }()

    private static let directSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 1800
        return URLSession(configuration: cfg)
    }()

    static func performNetworkRequest(_ req: URLRequest, bypassSystemProxy: Bool) async throws -> (Data, URLResponse) {
        let sanitizedEndpoint = (req.url?.absoluteString ?? "未知地址")
            .replacingOccurrences(of: #"([?&]key=)[^&]+"#, with: "$1***", options: .regularExpression)

        if bypassSystemProxy {
            do {
                return try await directSession.data(for: req)
            } catch is CancellationError {
                throw AIError.cancelled
            } catch let err as URLError where err.code == .cancelled {
                throw AIError.cancelled
            } catch let err as URLError {
                throw AIError.networkError(sanitizedEndpoint, err.errorCode, err.localizedDescription)
            }
        }

        do {
            return try await defaultSession.data(for: req)
        } catch is CancellationError {
            throw AIError.cancelled
        } catch let err as URLError where err.code == .cancelled {
            throw AIError.cancelled
        } catch let err as URLError {
            let retryDirectCodes: Set<URLError.Code> = [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .secureConnectionFailed, .notConnectedToInternet]
            if retryDirectCodes.contains(err.code) {
                do {
                    return try await directSession.data(for: req)
                } catch is CancellationError {
                    throw AIError.cancelled
                } catch let directErr as URLError where directErr.code == .cancelled {
                    throw AIError.cancelled
                } catch let directErr as URLError {
                    throw AIError.networkError(sanitizedEndpoint, directErr.errorCode, directErr.localizedDescription)
                }
            }
            throw AIError.networkError(sanitizedEndpoint, err.errorCode, err.localizedDescription)
        }
    }

    static func parseDiffJSON(_ raw: String) throws -> BatchDiffResult {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else {
            throw AIError.invalidJSON(raw)
        }
        do {
            return try JSONDecoder().decode(BatchDiffResult.self, from: data)
        } catch {
            throw AIError.invalidJSON(cleaned)
        }
    }
}
