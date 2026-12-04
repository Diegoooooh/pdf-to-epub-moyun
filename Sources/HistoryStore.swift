import Foundation
import AppKit

/// 启动页自定义文件夹模型
struct BookFolder: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var iconName: String = "folder.fill"
    var colorName: String = "teal"
    var createdAt: Date = Date()
}

/// 启动页「书库与转换历史」本地完整工程存档管理器
/// 保存位置：~/Library/Application Support/MoYunEPUB/History/
struct ConversionHistoryEntry: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var author: String
    var lastModified: Date
    var sourcePDFPath: String?
    var lastExportedEPUBPath: String?
    var totalPages: Int
    var chapterCount: Int
    var ocrPageCount: Int
    var coverThumbnailData: Data?
    var folderID: UUID?
    var isStarred: Bool
    var bookDescription: String?

    init(
        id: UUID,
        title: String,
        author: String,
        lastModified: Date,
        sourcePDFPath: String?,
        lastExportedEPUBPath: String?,
        totalPages: Int,
        chapterCount: Int,
        ocrPageCount: Int,
        coverThumbnailData: Data?,
        folderID: UUID? = nil,
        isStarred: Bool = false,
        bookDescription: String? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.lastModified = lastModified
        self.sourcePDFPath = sourcePDFPath
        self.lastExportedEPUBPath = lastExportedEPUBPath
        self.totalPages = totalPages
        self.chapterCount = chapterCount
        self.ocrPageCount = ocrPageCount
        self.coverThumbnailData = coverThumbnailData
        self.folderID = folderID
        self.isStarred = isStarred
        self.bookDescription = bookDescription
    }

    enum CodingKeys: String, CodingKey {
        case id, title, author, lastModified, sourcePDFPath, lastExportedEPUBPath
        case totalPages, chapterCount, ocrPageCount, coverThumbnailData
        case folderID, isStarred, bookDescription
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.author = try c.decode(String.self, forKey: .author)
        self.lastModified = try c.decode(Date.self, forKey: .lastModified)
        self.sourcePDFPath = try c.decodeIfPresent(String.self, forKey: .sourcePDFPath)
        self.lastExportedEPUBPath = try c.decodeIfPresent(String.self, forKey: .lastExportedEPUBPath)
        self.totalPages = try c.decode(Int.self, forKey: .totalPages)
        self.chapterCount = try c.decode(Int.self, forKey: .chapterCount)
        self.ocrPageCount = try c.decode(Int.self, forKey: .ocrPageCount)
        self.coverThumbnailData = try c.decodeIfPresent(Data.self, forKey: .coverThumbnailData)
        self.folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        self.isStarred = (try? c.decodeIfPresent(Bool.self, forKey: .isStarred)) ?? false
        self.bookDescription = try? c.decodeIfPresent(String.self, forKey: .bookDescription)
    }
}

enum HistoryStore {
    private static let ioQueue = DispatchQueue(label: "com.moyun.epub.history.io", qos: .utility)

    private static var historyDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("MoYunEPUB/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var indexURL: URL {
        historyDir.appendingPathComponent("index.json")
    }

    private static var foldersURL: URL {
        historyDir.appendingPathComponent("folders.json")
    }

    private static func projectFileURL(for id: UUID) -> URL {
        historyDir.appendingPathComponent("\(id.uuidString).json")
    }

    static func loadEntries() -> [ConversionHistoryEntry] {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ConversionHistoryEntry].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.lastModified > $1.lastModified }
    }

    /// 异步写入历史存档，彻底避免大型 OCR 工程阻塞主线程
    static func saveProjectAsync(
        _ project: BookProject,
        exportedEPUBPath: String? = nil,
        completion: (([ConversionHistoryEntry]) -> Void)? = nil
    ) {
        ioQueue.async {
            saveProject(project, exportedEPUBPath: exportedEPUBPath)
            let updated = loadEntries()
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(updated)
                }
            }
        }
    }

    static func saveProject(_ project: BookProject, exportedEPUBPath: String? = nil) {
        let encoder = JSONEncoder()
        if let projectData = try? encoder.encode(project) {
            try? projectData.write(to: projectFileURL(for: project.id), options: .atomic)
        }

        var entries = loadEntries()
        let existing = entries.first(where: { $0.id == project.id })
        let thumbData = makeCoverThumbnail(from: project.coverImageData)

        let newEntry = ConversionHistoryEntry(
            id: project.id,
            title: project.title.isEmpty ? "未命名书籍" : project.title,
            author: project.author.isEmpty ? "佚名" : project.author,
            lastModified: Date(),
            sourcePDFPath: project.sourcePDFPath,
            lastExportedEPUBPath: exportedEPUBPath ?? existing?.lastExportedEPUBPath,
            totalPages: project.totalPages,
            chapterCount: project.chapters.count,
            ocrPageCount: project.ocrPageCount,
            coverThumbnailData: thumbData,
            folderID: existing?.folderID,
            isStarred: existing?.isStarred ?? false,
            bookDescription: existing?.bookDescription
        )

        entries.removeAll(where: { $0.id == project.id })
        entries.insert(newEntry, at: 0)

        if entries.count > 40 {
            let dropped = entries.suffix(from: 40)
            for item in dropped {
                try? FileManager.default.removeItem(at: projectFileURL(for: item.id))
            }
            entries = Array(entries.prefix(40))
        }

        if let indexData = try? encoder.encode(entries) {
            try? indexData.write(to: indexURL, options: .atomic)
        }
    }

    static func loadProject(id: UUID) -> BookProject? {
        guard let data = try? Data(contentsOf: projectFileURL(for: id)),
              let project = try? JSONDecoder().decode(BookProject.self, from: data) else {
            return nil
        }
        let (cleaned, fixes) = sanitizeProjectLaTeXArtifacts(project)
        if fixes > 0 {
            saveProjectAsync(cleaned)
        }
        return cleaned
    }

    /// 清洗工程中所有历史遗留的 PaddleOCR LaTeX 上标符号（如 $^{[2]}$、$^{\text{①}}$、$^{[[fn:2]]}$）
    static func sanitizeProjectLaTeXArtifacts(_ project: BookProject) -> (project: BookProject, cleanedCount: Int) {
        var copy = project
        var count = 0
        for cIdx in copy.chapters.indices {
            let newTitle = TextFidelityEngine.cleanPaddleLaTeXFootnotes(copy.chapters[cIdx].title)
            if newTitle != copy.chapters[cIdx].title {
                copy.chapters[cIdx].title = newTitle
                count += 1
            }
            for bIdx in copy.chapters[cIdx].blocks.indices {
                if copy.chapters[cIdx].blocks[bIdx].kind == .image {
                    if TextFidelityEngine.isAutoPlaceholderImageCaption(copy.chapters[cIdx].blocks[bIdx].imageCaption) {
                        copy.chapters[cIdx].blocks[bIdx].imageCaption = nil
                        count += 1
                    }
                    continue
                }
                guard copy.chapters[cIdx].blocks[bIdx].kind != .divider else { continue }
                let oldText = copy.chapters[cIdx].blocks[bIdx].text
                let newText = TextFidelityEngine.cleanPaddleLaTeXFootnotes(oldText)
                if newText != oldText {
                    copy.chapters[cIdx].blocks[bIdx].text = newText
                    count += 1
                }
            }
            for fIdx in copy.chapters[cIdx].footnotes.indices {
                let oldFn = copy.chapters[cIdx].footnotes[fIdx].text
                let newFn = TextFidelityEngine.cleanPaddleLaTeXFootnotes(oldFn)
                if newFn != oldFn {
                    copy.chapters[cIdx].footnotes[fIdx].text = newFn
                    count += 1
                }
            }
        }
        return (copy, count)
    }

    /// 启动时自动扫描并批量清洗所有已有历史存档文件中的 LaTeX 异常符号
    static func sanitizeAllSavedProjectsAsync(completion: ((Int) -> Void)? = nil) {
        ioQueue.async {
            let entries = loadEntries()
            var totalFixed = 0
            let encoder = JSONEncoder()
            for entry in entries {
                let url = projectFileURL(for: entry.id)
                guard let data = try? Data(contentsOf: url),
                      let proj = try? JSONDecoder().decode(BookProject.self, from: data) else { continue }
                let (cleaned, fixes) = sanitizeProjectLaTeXArtifacts(proj)
                if fixes > 0 {
                    totalFixed += fixes
                    if let outData = try? encoder.encode(cleaned) {
                        try? outData.write(to: url, options: .atomic)
                    }
                }
            }
            if let completion = completion {
                DispatchQueue.main.async { completion(totalFixed) }
            }
        }
    }

    static func deleteEntry(id: UUID) {
        ioQueue.sync {
            var entries = loadEntries()
            entries.removeAll(where: { $0.id == id })
            try? FileManager.default.removeItem(at: projectFileURL(for: id))
            if let indexData = try? JSONEncoder().encode(entries) {
                try? indexData.write(to: indexURL, options: .atomic)
            }
        }
    }

    // MARK: - Custom Folders & Entry Metadata Persistence

    static func loadFolders() -> [BookFolder] {
        guard let data = try? Data(contentsOf: foldersURL),
              let decoded = try? JSONDecoder().decode([BookFolder].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveFolders(_ folders: [BookFolder]) {
        ioQueue.sync {
            if let data = try? JSONEncoder().encode(folders) {
                try? data.write(to: foldersURL, options: .atomic)
            }
        }
    }

    static func updateEntryMetadata(
        id: UUID,
        folderID: UUID?? = nil,
        isStarred: Bool? = nil,
        bookDescription: String?? = nil
    ) -> [ConversionHistoryEntry] {
        ioQueue.sync {
            var entries = loadEntries()
            if let idx = entries.firstIndex(where: { $0.id == id }) {
                if let newFolder = folderID {
                    entries[idx].folderID = newFolder
                }
                if let newStar = isStarred {
                    entries[idx].isStarred = newStar
                }
                if let newDesc = bookDescription {
                    entries[idx].bookDescription = newDesc
                }
                if let indexData = try? JSONEncoder().encode(entries) {
                    try? indexData.write(to: indexURL, options: .atomic)
                }
            }
            return entries
        }
    }

    static func updateEntryMetadataAsync(
        id: UUID,
        folderID: UUID?? = nil,
        isStarred: Bool? = nil,
        bookDescription: String?? = nil
    ) {
        ioQueue.async {
            var entries = loadEntries()
            if let idx = entries.firstIndex(where: { $0.id == id }) {
                if let newFolder = folderID {
                    entries[idx].folderID = newFolder
                }
                if let newStar = isStarred {
                    entries[idx].isStarred = newStar
                }
                if let newDesc = bookDescription {
                    entries[idx].bookDescription = newDesc
                }
                if let indexData = try? JSONEncoder().encode(entries) {
                    try? indexData.write(to: indexURL, options: .atomic)
                }
            }
        }
    }

    static func clearFolderFromEntries(folderID: UUID) -> [ConversionHistoryEntry] {
        ioQueue.sync {
            var entries = loadEntries()
            var changed = false
            for i in entries.indices where entries[i].folderID == folderID {
                entries[i].folderID = nil
                changed = true
            }
            if changed, let indexData = try? JSONEncoder().encode(entries) {
                try? indexData.write(to: indexURL, options: .atomic)
            }
            return entries
        }
    }

    static func updateProjectCover(id: UUID, coverImageData: Data?) -> [ConversionHistoryEntry] {
        ioQueue.sync {
            let projURL = projectFileURL(for: id)
            if let data = try? Data(contentsOf: projURL),
               var proj = try? JSONDecoder().decode(BookProject.self, from: data) {
                proj.coverImageData = coverImageData
                if let encoded = try? JSONEncoder().encode(proj) {
                    try? encoded.write(to: projURL, options: .atomic)
                }
            }

            var entries = loadEntries()
            if let idx = entries.firstIndex(where: { $0.id == id }) {
                entries[idx].coverThumbnailData = makeCoverThumbnail(from: coverImageData)
                if let indexData = try? JSONEncoder().encode(entries) {
                    try? indexData.write(to: indexURL, options: .atomic)
                }
            }
            return entries
        }
    }

    private static func makeCoverThumbnail(from data: Data?) -> Data? {
        guard let data = data,
              let nsImage = NSImage(data: data),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return PDFExtractionEngine.encodeJPEG(cgImage: cgImage, maxWidth: 160, quality: 0.72)
    }
}
