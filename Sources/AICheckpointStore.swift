import Foundation

/// 差异指令模式（Diff/Patch）单批返回结构，可持久化用于断点续传
struct BatchDiffResult: Codable, Equatable {
    struct ChapterMark: Codable, Equatable {
        let id: Int
        let level: Int
        let title: String?

        enum CodingKeys: String, CodingKey { case id, level, title }
        init(id: Int, level: Int = 1, title: String? = nil) {
            self.id = id; self.level = level; self.title = title
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = (try? c.decode(Int.self, forKey: .id)) ?? 0
            self.level = (try? c.decode(Int.self, forKey: .level)) ?? 1
            self.title = try? c.decode(String.self, forKey: .title)
        }
    }

    struct HeadingMark: Codable, Equatable {
        let id: Int
        let level: Int

        enum CodingKeys: String, CodingKey { case id, level }
        init(id: Int, level: Int = 2) { self.id = id; self.level = level }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = (try? c.decode(Int.self, forKey: .id)) ?? 0
            self.level = (try? c.decode(Int.self, forKey: .level)) ?? 2
        }
    }

    struct TextFix: Codable, Equatable {
        let id: Int
        let text: String

        enum CodingKeys: String, CodingKey { case id, text }
        init(id: Int, text: String) { self.id = id; self.text = text }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = (try? c.decode(Int.self, forKey: .id)) ?? 0
            self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        }
    }

    struct FootnotePatch: Codable, Equatable {
        let marker: String
        let text: String
        let refBlockId: Int?
        let sourceBlockId: Int?

        enum CodingKeys: String, CodingKey { case marker, text, refBlockId, sourceBlockId }
        init(marker: String, text: String, refBlockId: Int? = nil, sourceBlockId: Int? = nil) {
            self.marker = marker; self.text = text; self.refBlockId = refBlockId; self.sourceBlockId = sourceBlockId
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let s = try? c.decode(String.self, forKey: .marker) {
                self.marker = s
            } else if let n = try? c.decode(Int.self, forKey: .marker) {
                self.marker = String(n)
            } else {
                self.marker = "1"
            }
            self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
            self.refBlockId = try? c.decode(Int.self, forKey: .refBlockId)
            self.sourceBlockId = try? c.decode(Int.self, forKey: .sourceBlockId)
        }
    }

    var delete: [Int] = []
    var merges: [[Int]] = []
    var chapters: [ChapterMark] = []
    var headings: [HeadingMark] = []
    var quotes: [Int] = []
    var letters: [Int] = []
    var captions: [Int] = []
    var fixes: [TextFix] = []
    var footnotes: [FootnotePatch] = []

    enum CodingKeys: String, CodingKey {
        case delete, merges, chapters, headings, quotes, letters, captions, fixes, footnotes
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.delete = (try? c.decode([Int].self, forKey: .delete)) ?? []
        self.merges = (try? c.decode([[Int]].self, forKey: .merges)) ?? []
        self.chapters = (try? c.decode([ChapterMark].self, forKey: .chapters)) ?? []
        self.headings = (try? c.decode([HeadingMark].self, forKey: .headings)) ?? []
        self.quotes = (try? c.decode([Int].self, forKey: .quotes)) ?? []
        self.letters = (try? c.decode([Int].self, forKey: .letters)) ?? []
        self.captions = (try? c.decode([Int].self, forKey: .captions)) ?? []
        self.fixes = (try? c.decode([TextFix].self, forKey: .fixes)) ?? []
        self.footnotes = (try? c.decode([FootnotePatch].self, forKey: .footnotes)) ?? []
    }
}

/// 持久化断点续传状态（每完成 1 批立刻原子写盘，彻底杜绝中断丢进度）
struct AICheckpointState: Codable {
    var projectID: UUID
    var modeRaw: String // "importOCR" | "wholeBook" | "singleChapter"
    var targetChapterID: UUID?
    var totalBatches: Int
    var completedBatches: [Int: BatchDiffResult] // 1-based batchIndex -> diff
    var totalPromptTokens: Int
    var totalCacheHitTokens: Int
    var totalCompletionTokens: Int
    var updatedAt: Date

    var completedCount: Int { completedBatches.count }
    var remainingCount: Int { max(0, totalBatches - completedBatches.count) }
    var isComplete: Bool { completedBatches.count >= totalBatches && totalBatches > 0 }
}

enum AICheckpointStore {
    private static let ioQueue = DispatchQueue(label: "com.moyun.epub.checkpoint.io", qos: .utility)

    private static var checkpointDir: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let preferred = appSupport.appendingPathComponent("MoYunEPUB/Checkpoints", isDirectory: true)
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred
        }
        let fallback = fm.temporaryDirectory.appendingPathComponent("MoYunEPUB/Checkpoints", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    private static func fileURL(for projectID: UUID) -> URL {
        checkpointDir.appendingPathComponent("\(projectID.uuidString).json")
    }

    static func save(_ state: AICheckpointState) {
        ioQueue.sync {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: fileURL(for: state.projectID), options: .atomic)
            }
        }
    }

    static func load(for projectID: UUID) -> AICheckpointState? {
        ioQueue.sync {
            guard let data = try? Data(contentsOf: fileURL(for: projectID)),
                  let decoded = try? JSONDecoder().decode(AICheckpointState.self, from: data) else {
                return nil
            }
            return decoded
        }
    }

    static func clear(for projectID: UUID) {
        ioQueue.sync {
            try? FileManager.default.removeItem(at: fileURL(for: projectID))
        }
    }
}

/// 双模型实时接力流水线持久化断点（按 PDF 路径 + 大小哈希定位，每完成 1 批 4 页立刻原子落盘）
struct DualChunkOutput: Codable {
    var chunkIndex: Int // 1-based
    var blocks: [ContentBlock]
    var chapterSplits: [Int: Int] // block index -> heading level
    var footnotes: [String: String]
    var rawFootnotes: [FootnoteItem]
    var fidelityIssues: [QualityIssue]
    var textPages: Int
    var ocrPages: Int
}

struct DualModelCheckpointState: Codable {
    var pdfKey: String
    var pdfPath: String
    var totalPages: Int
    var totalChunks: Int
    var completedChunks: [Int: DualChunkOutput]
    var totalPromptTokens: Int
    var totalCacheHitTokens: Int
    var totalCompletionTokens: Int
    var updatedAt: Date

    var completedCount: Int { completedChunks.count }
    var remainingCount: Int { max(0, totalChunks - completedChunks.count) }
    var isComplete: Bool { completedChunks.count >= totalChunks && totalChunks > 0 }
}

enum DualModelCheckpointStore {
    private static let ioQueue = DispatchQueue(label: "com.moyun.epub.dual.checkpoint.io", qos: .utility)

    static func makePDFKey(for url: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let raw = "\(url.path)|\(size)"
        var hash: UInt64 = 14695981039346656037
        for b in raw.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private static var checkpointDir: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let preferred = appSupport.appendingPathComponent("MoYunEPUB/DualCheckpoints", isDirectory: true)
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred
        }
        let fallback = fm.temporaryDirectory.appendingPathComponent("MoYunEPUB/DualCheckpoints", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    private static func fileURL(for pdfKey: String) -> URL {
        checkpointDir.appendingPathComponent("dual_\(pdfKey).json")
    }

    static func save(_ state: DualModelCheckpointState) {
        ioQueue.sync {
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: fileURL(for: state.pdfKey), options: .atomic)
            }
        }
    }

    static func load(for pdfURL: URL) -> DualModelCheckpointState? {
        let key = makePDFKey(for: pdfURL)
        return ioQueue.sync {
            guard let data = try? Data(contentsOf: fileURL(for: key)),
                  let decoded = try? JSONDecoder().decode(DualModelCheckpointState.self, from: data) else {
                return nil
            }
            return decoded
        }
    }

    static func clear(for pdfURL: URL) {
        let key = makePDFKey(for: pdfURL)
        ioQueue.sync {
            try? FileManager.default.removeItem(at: fileURL(for: key))
        }
    }
}
