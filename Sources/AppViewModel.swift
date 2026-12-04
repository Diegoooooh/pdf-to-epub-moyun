import Foundation
import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

struct PDFCoverPickerTarget: Identifiable {
    let id: UUID
    let entryID: UUID?
    let title: String
    let pdfPath: String
    let totalPages: Int
}

@MainActor
final class AppViewModel: ObservableObject {

    struct UndoSnapshot {
        let project: BookProject
        let selectedChapterID: UUID?
        let selectedBlockID: UUID?
        let actionName: String
    }

    @Published var project: BookProject? = nil
    @Published var selectedChapterID: UUID? = nil
    @Published var selectedChapterIDs: Set<UUID> = []
    @Published var selectedBlockID: UUID? = nil

    @Published var isExtracting: Bool = false
    @Published var isRepairingEPUBs: Bool = false
    @Published var extractionProgress: ExtractionProgress = ExtractionProgress()

    @Published var previewTone: KindlePreviewTone = .paper
    @Published var previewFontSize: Int = 16

    @Published var showSettingsSheet: Bool = false
    @Published var showClutterCleanupSheet: Bool = false
    @Published var showGeminiSettingsSheet: Bool = false
    @Published var preferredAPISettingsTab: Int = 0
    @Published var showAILogHistorySheet: Bool = false
    @Published var showQualityCheckSheet: Bool = false
    @Published var showGlobalFindReplaceSheet: Bool = false
    @Published var pdfCoverPickerTarget: PDFCoverPickerTarget? = nil
    @Published var lastErrorIsAI: Bool = false

    // MARK: - 2-Mode PDF Import Selection
    @Published var selectedImportMode: PDFImportMode = PDFImportMode.fromStored(UserDefaults.standard.string(forKey: "MoYunEPUB.PDFImportMode")) {
        didSet { UserDefaults.standard.set(selectedImportMode.rawValue, forKey: "MoYunEPUB.PDFImportMode") }
    }
    @Published var pendingImportPDFURL: URL? = nil

    // MARK: - Dual-Model AI Polishing, Live Telemetry & Checkpoints
    @Published var geminiConfig: GeminiAPIConfig = GeminiAPIConfig.load()
    @Published var isAIPolishing: Bool = false
    @Published var aiLiveStats: AILiveStats = AILiveStats()
    @Published var aiLiveLogs: [AILogEntry] = []
    @Published var activeCheckpoint: AICheckpointState? = nil
    @Published var activeDualCheckpoint: DualModelCheckpointState? = nil
    private var aiPolishTask: Task<Void, Never>? = nil
    @Published var statusBannerMessage: String? = nil
    @Published var errorMessage: String? = nil
    @Published var blockFilterText: String = ""
    @Published var blockKindFilter: BlockKind? = nil

    // MARK: - Workbench AI Chat Command Bar
    @Published var aiChatScope: AIChatScope = .currentChapter
    @Published var aiChatInput: String = ""
    @Published var aiChatMessages: [AIChatMessage] = []
    @Published var isAIChatBusy: Bool = false
    @Published var aiChatProgressText: String = ""
    private var aiChatTask: Task<Void, Never>? = nil

    // MARK: - Conversion History & Custom Folders
    @Published var historyEntries: [ConversionHistoryEntry] = []
    @Published var bookFolders: [BookFolder] = []

    // MARK: - 50-Step Global Undo / Redo Stack (Lightweight: images offloaded to vault!)
    @Published private(set) var undoStack: [UndoSnapshot] = []
    @Published private(set) var redoStack: [UndoSnapshot] = []
    private let maxUndoSteps = 50
    private var lastTextUndoTime: Date = .distantPast
    private var lastTextUndoBlockID: UUID? = nil

    // Memory optimization: keep heavy image bytes once in vault + Base64 preview cache
    private var blockImageVault: [UUID: Data] = [:]
    private var coverImageVault: Data? = nil
    private var previewImageDataURICache: [UUID: String] = [:]

    init() {
        refreshHistory()
        HistoryStore.sanitizeAllSavedProjectsAsync { [weak self] fixedCount in
            if fixedCount > 0 {
                self?.flashStatus("已自动清理历史存档中 \(fixedCount) 处异常上标符号（$^{...}$）。")
            }
        }
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoActionName: String { undoStack.last?.actionName ?? "" }
    var redoActionName: String { redoStack.last?.actionName ?? "" }

    // MARK: - Lightweight Undo / Redo Operations

    private func dehydrateProjectForUndo(_ proj: BookProject) -> BookProject {
        var light = proj
        if let cover = proj.coverImageData {
            coverImageVault = cover
            light.coverImageData = nil
        }
        for cIdx in light.chapters.indices {
            for bIdx in light.chapters[cIdx].blocks.indices {
                if let img = light.chapters[cIdx].blocks[bIdx].imageData {
                    let bid = light.chapters[cIdx].blocks[bIdx].id
                    blockImageVault[bid] = img
                    light.chapters[cIdx].blocks[bIdx].imageData = nil
                }
            }
        }
        return light
    }

    private func rehydrateProjectFromUndo(_ light: BookProject) -> BookProject {
        var restored = light
        if restored.coverImageData == nil {
            restored.coverImageData = coverImageVault
        }
        for cIdx in restored.chapters.indices {
            for bIdx in restored.chapters[cIdx].blocks.indices {
                if restored.chapters[cIdx].blocks[bIdx].kind == .image && restored.chapters[cIdx].blocks[bIdx].imageData == nil {
                    let bid = restored.chapters[cIdx].blocks[bIdx].id
                    restored.chapters[cIdx].blocks[bIdx].imageData = blockImageVault[bid]
                }
            }
        }
        return restored
    }

    func recordUndoSnapshot(actionName: String) {
        guard let proj = project else { return }
        let snap = UndoSnapshot(
            project: dehydrateProjectForUndo(proj),
            selectedChapterID: selectedChapterID,
            selectedBlockID: selectedBlockID,
            actionName: actionName
        )
        undoStack.append(snap)
        if undoStack.count > maxUndoSteps {
            undoStack.removeFirst(undoStack.count - maxUndoSteps)
        }
        redoStack.removeAll()
    }

    /// 针对正文实时打字的防抖快照（每段编辑间隔 > 2.5 秒自动记一个撤回点）
    func recordDebouncedTextEditSnapshot(blockID: UUID) {
        let now = Date()
        if lastTextUndoBlockID != blockID || now.timeIntervalSince(lastTextUndoTime) > 2.5 {
            recordUndoSnapshot(actionName: "编辑段落文字")
            lastTextUndoBlockID = blockID
            lastTextUndoTime = now
        }
    }

    func undo() {
        guard let currentProj = project, let previous = undoStack.popLast() else { return }
        let currentSnap = UndoSnapshot(
            project: dehydrateProjectForUndo(currentProj),
            selectedChapterID: selectedChapterID,
            selectedBlockID: selectedBlockID,
            actionName: previous.actionName
        )
        redoStack.append(currentSnap)
        let restored = rehydrateProjectFromUndo(previous.project)
        project = restored
        selectedChapterID = previous.selectedChapterID ?? restored.chapters.first?.id
        selectedBlockID = previous.selectedBlockID
        saveCurrentProjectToHistory()
        flashStatus("已撤回：\(previous.actionName)")
    }

    func redo() {
        guard let currentProj = project, let next = redoStack.popLast() else { return }
        let currentSnap = UndoSnapshot(
            project: dehydrateProjectForUndo(currentProj),
            selectedChapterID: selectedChapterID,
            selectedBlockID: selectedBlockID,
            actionName: next.actionName
        )
        undoStack.append(currentSnap)
        let restored = rehydrateProjectFromUndo(next.project)
        project = restored
        selectedChapterID = next.selectedChapterID ?? restored.chapters.first?.id
        selectedBlockID = next.selectedBlockID
        saveCurrentProjectToHistory()
        flashStatus("已前进恢复：\(next.actionName)")
    }

    private func clearUndoHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        blockImageVault.removeAll()
        coverImageVault = nil
        previewImageDataURICache.removeAll()
        lastTextUndoBlockID = nil
    }

    // MARK: - History Persistence

    func refreshHistory() {
        historyEntries = HistoryStore.loadEntries()
        bookFolders = HistoryStore.loadFolders()
    }

    func saveCurrentProjectToHistory(exportedEPUBPath: String? = nil) {
        guard let proj = project else { return }
        HistoryStore.saveProjectAsync(proj, exportedEPUBPath: exportedEPUBPath) { [weak self] updated in
            self?.historyEntries = updated
        }
    }

    // MARK: - Crash-Proof UUID-Based SwiftUI Bindings

    func chapterTitleBinding(chapterID: UUID) -> Binding<String> {
        Binding(
            get: { self.project?.chapters.first(where: { $0.id == chapterID })?.title ?? "" },
            set: { newVal in
                guard let cIdx = self.project?.chapters.firstIndex(where: { $0.id == chapterID }) else { return }
                self.project?.chapters[cIdx].title = newVal
            }
        )
    }

    func blockKindBinding(chapterID: UUID, blockID: UUID) -> Binding<BlockKind> {
        Binding(
            get: {
                self.project?.chapters.first(where: { $0.id == chapterID })?
                    .blocks.first(where: { $0.id == blockID })?.kind ?? .paragraph
            },
            set: { newKind in
                self.updateBlockKind(blockID: blockID, kind: newKind)
            }
        )
    }

    func blockTextBinding(chapterID: UUID, blockID: UUID) -> Binding<String> {
        Binding(
            get: {
                self.project?.chapters.first(where: { $0.id == chapterID })?
                    .blocks.first(where: { $0.id == blockID })?.text ?? ""
            },
            set: { newVal in
                guard let cIdx = self.project?.chapters.firstIndex(where: { $0.id == chapterID }),
                      let bIdx = self.project?.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }) else { return }
                self.recordDebouncedTextEditSnapshot(blockID: blockID)
                self.project?.chapters[cIdx].blocks[bIdx].text = newVal
            }
        )
    }

    func blockImageCaptionBinding(chapterID: UUID, blockID: UUID) -> Binding<String> {
        Binding(
            get: {
                self.project?.chapters.first(where: { $0.id == chapterID })?
                    .blocks.first(where: { $0.id == blockID })?.imageCaption ?? ""
            },
            set: { newVal in
                guard let cIdx = self.project?.chapters.firstIndex(where: { $0.id == chapterID }),
                      let bIdx = self.project?.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }) else { return }
                self.project?.chapters[cIdx].blocks[bIdx].imageCaption = newVal
            }
        )
    }

    func footnoteMarkerBinding(chapterID: UUID, footnoteID: UUID) -> Binding<String> {
        Binding(
            get: {
                self.project?.chapters.first(where: { $0.id == chapterID })?
                    .footnotes.first(where: { $0.id == footnoteID })?.marker ?? ""
            },
            set: { newVal in
                guard let cIdx = self.project?.chapters.firstIndex(where: { $0.id == chapterID }),
                      let fIdx = self.project?.chapters[cIdx].footnotes.firstIndex(where: { $0.id == footnoteID }) else { return }
                self.project?.chapters[cIdx].footnotes[fIdx].marker = newVal
            }
        )
    }

    func footnoteTextBinding(chapterID: UUID, footnoteID: UUID) -> Binding<String> {
        Binding(
            get: {
                self.project?.chapters.first(where: { $0.id == chapterID })?
                    .footnotes.first(where: { $0.id == footnoteID })?.text ?? ""
            },
            set: { newVal in
                guard let cIdx = self.project?.chapters.firstIndex(where: { $0.id == chapterID }),
                      let fIdx = self.project?.chapters[cIdx].footnotes.firstIndex(where: { $0.id == footnoteID }) else { return }
                self.project?.chapters[cIdx].footnotes[fIdx].text = newVal
            }
        )
    }

    func openHistoryEntry(_ entry: ConversionHistoryEntry) {
        if let loaded = HistoryStore.loadProject(id: entry.id) {
            clearUndoHistory()
            project = loaded
            selectedChapterID = loaded.chapters.first?.id
            selectedBlockID = loaded.chapters.first?.blocks.first?.id
            refreshActiveCheckpoint()
            if let cp = activeCheckpoint {
                flashStatus("已恢复「\(loaded.title)」，检测到未完成的 AI 任务（已完成 \(cp.completedCount)/\(cp.totalBatches) 批），可点「断点续传」继续。")
            } else {
                flashStatus("已从转换历史恢复「\(loaded.title)」（无需重新 OCR），可继续精修。")
            }
        } else {
            errorMessage = "未找到「\(entry.title)」的本地工程存档，可能已被手动清理。"
        }
    }

    func deleteHistoryEntry(_ entry: ConversionHistoryEntry) {
        HistoryStore.deleteEntry(id: entry.id)
        refreshHistory()
    }

    @discardableResult
    func createBookFolder(name: String, iconName: String = "folder.fill", colorName: String = "teal") -> BookFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = BookFolder(name: trimmed, iconName: iconName, colorName: colorName)
        bookFolders.append(folder)
        HistoryStore.saveFolders(bookFolders)
        flashStatus("已新建文件夹「\(trimmed)」。")
        return folder
    }

    func renameBookFolder(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = bookFolders.firstIndex(where: { $0.id == id }) else { return }
        bookFolders[idx].name = trimmed
        HistoryStore.saveFolders(bookFolders)
        flashStatus("已重命名文件夹为「\(trimmed)」。")
    }

    func deleteBookFolder(id: UUID) {
        guard let idx = bookFolders.firstIndex(where: { $0.id == id }) else { return }
        let name = bookFolders[idx].name
        bookFolders.remove(at: idx)
        HistoryStore.saveFolders(bookFolders)
        historyEntries = HistoryStore.clearFolderFromEntries(folderID: id)
        flashStatus("已删除文件夹「\(name)」（其中的书籍已保留在「全部书籍」）。")
    }

    func assignHistoryEntry(entryID: UUID, toFolder folderID: UUID?) {
        historyEntries = HistoryStore.updateEntryMetadata(id: entryID, folderID: .some(folderID), isStarred: nil)
        if let fid = folderID, let f = bookFolders.first(where: { $0.id == fid }) {
            flashStatus("已归入文件夹「\(f.name)」。")
        } else {
            flashStatus("已从文件夹移出。")
        }
    }

    func toggleHistoryEntryStar(entryID: UUID) {
        guard let entry = historyEntries.first(where: { $0.id == entryID }) else { return }
        historyEntries = HistoryStore.updateEntryMetadata(id: entryID, folderID: nil, isStarred: !entry.isStarred)
    }

    func updateHistoryEntryDescription(entryID: UUID, description: String) {
        let trimmedOrNil: String? = description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
        if let idx = historyEntries.firstIndex(where: { $0.id == entryID }) {
            historyEntries[idx].bookDescription = trimmedOrNil
        }
        HistoryStore.updateEntryMetadataAsync(id: entryID, bookDescription: .some(trimmedOrNil))
    }

    func revealExportedEPUB(path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            errorMessage = "该 EPUB 文件已被移动或删除：\(path)"
        }
    }

    func returnToWelcomeScreen() {
        saveCurrentProjectToHistory()
        clearUndoHistory()
        project = nil
        selectedChapterID = nil
        selectedBlockID = nil
        statusBannerMessage = nil
    }

    // MARK: - Computed Properties

    var selectedChapterIndex: Int? {
        guard let project = project, let cid = selectedChapterID else { return nil }
        return project.chapters.firstIndex(where: { $0.id == cid })
    }

    var currentChapter: BookChapter? {
        guard let project = project, let idx = selectedChapterIndex else { return nil }
        return project.chapters[idx]
    }

    var previewHTML: String {
        guard let project = project,
              let idx = selectedChapterIndex else {
            return "<html><body style='font-family:-apple-system;color:#888;padding:40px;text-align:center;'>请在左侧选择一个章节以预览 Kindle 排版效果</body></html>"
        }
        let chapter = project.chapters[idx]
        let previewBodyFontURL: String? = project.settings.embedBodyFont
            ? FontEmbedManager.resolveBodyFont(settings: project.settings)?.url.absoluteString
            : nil
        let previewKaitiFontURL: String? = project.settings.embedKaitiFont
            ? FontEmbedManager.resolveKaitiFont(settings: project.settings)?.url.absoluteString
            : nil
        return EPUBRenderer.renderChapterXHTML(
            chapter: chapter,
            chapterIndex: idx + 1,
            language: project.language,
            settings: project.settings,
            imageSrcResolver: { [weak self] block in
                if let cached = self?.previewImageDataURICache[block.id] {
                    return cached
                }
                guard let data = block.imageData else { return nil }
                let uri = "data:image/jpeg;base64,\(data.base64EncodedString())"
                self?.previewImageDataURICache[block.id] = uri
                return uri
            },
            forPreview: true,
            previewTone: previewTone,
            previewFontSizePx: previewFontSize,
            embeddedBodyFontFilename: previewBodyFontURL,
            embeddedKaitiFontFilename: previewKaitiFontURL
        )
    }

    // MARK: - Import PDF or EPUB

    func openPDFPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要编辑或转换的 PDF / EPUB 文件"
        var types: [UTType] = [.pdf]
        if let epubType = UTType(filenameExtension: "epub") {
            types.append(epubType)
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            importDocument(from: url)
        }
    }

    func importDocument(from url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "epub" {
            importEPUB(from: url)
        } else {
            importPDF(from: url)
        }
    }

    func importEPUB(from url: URL) {
        let currentSettings = project?.settings ?? TypesettingSettings()
        isExtracting = true
        errorMessage = nil
        statusBannerMessage = nil
        extractionProgress = ExtractionProgress(currentPage: 0, totalPages: 1, stageDescription: "正在打开并解析 EPUB 电子书...")

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let rawLoaded = try EPUBImporter.importProject(
                    from: url,
                    settings: currentSettings,
                    progressHandler: { prog in
                        DispatchQueue.main.async {
                            self.extractionProgress = prog
                        }
                    }
                )
                let (loaded, latexFixed) = HistoryStore.sanitizeProjectLaTeXArtifacts(rawLoaded)
                DispatchQueue.main.async {
                    self.clearUndoHistory()
                    self.project = loaded
                    self.selectedChapterID = loaded.chapters.first?.id
                    self.selectedBlockID = loaded.chapters.first?.blocks.first?.id
                    self.isExtracting = false
                    self.saveCurrentProjectToHistory()
                    let fixNote = latexFixed > 0 ? "，并自动清理了 \(latexFixed) 处异常上标符号" : ""
                    self.flashStatus("EPUB 导入完成：共加载 \(loaded.chapters.count) 个章节\(fixNote)。")
                }
            } catch {
                DispatchQueue.main.async {
                    self.isExtracting = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func importPDF(from url: URL) {
        if project != nil {
            pendingImportPDFURL = url
            return
        }
        startPDFImport(from: url, mode: selectedImportMode)
    }

    func startPDFImport(from url: URL, mode: PDFImportMode) {
        let currentSettings = project?.settings ?? TypesettingSettings()
        errorMessage = nil
        statusBannerMessage = nil

        switch mode {
        case .offlineOnly:
            isExtracting = true
            extractionProgress = ExtractionProgress(currentPage: 0, totalPages: 1, stageDescription: "正在解析 PDF...")
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let extracted = try PDFExtractionEngine.extractProject(
                        from: url,
                        settings: currentSettings,
                        progressHandler: { prog in
                            DispatchQueue.main.async { self.extractionProgress = prog }
                        }
                    )
                    DispatchQueue.main.async {
                        self.clearUndoHistory()
                        self.project = extracted
                        self.selectedChapterID = extracted.chapters.first?.id
                        self.selectedBlockID = extracted.chapters.first?.blocks.first?.id
                        self.isExtracting = false
                        self.saveCurrentProjectToHistory()
                        let imgCount = extracted.chapters.flatMap(\.blocks).filter { $0.kind == .image }.count
                        self.flashStatus("离线解析完成（\(extracted.totalPages) 页，插图 \(imgCount) 张）。")
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.isExtracting = false
                        self.errorMessage = error.localizedDescription
                    }
                }
            }

        case .aiDualModelPipeline:
            if !geminiConfig.hasActiveOCRKey {
                preferredAPISettingsTab = 0
                showGeminiSettingsSheet = true
                let missingName = geminiConfig.ocrServiceType == .baiduPaddleOCR ? "百度 AI Studio 访问令牌" : "视觉 OCR API Key"
                flashStatus("请先在「OCR 接口」页签填写\(missingName)。")
                return
            }
            geminiConfig.save()
            let cfg = geminiConfig
            let isPaddle = (cfg.ocrServiceType == .baiduPaddleOCR)
            let ocrTag = isPaddle ? "PaddleOCR (\(cfg.paddleModel))" : cfg.visionModelName
            let title = cfg.hasTextKey ? "墨韵精排工作中…" : "云端识图解析中…"
            let doneLabel = cfg.hasTextKey ? "智能识图与精排" : "云端识图解析"
            beginAILiveSession(modeTitle: title)
            aiLiveStats.providerAndModel = cfg.hasTextKey ? "\(ocrTag) → \(cfg.provider.shortName) · \(cfg.modelName)" : ocrTag
            aiPolishTask = Task {
                do {
                    let res = try await GeminiAIService.runDualModelPipeline(
                        pdfURL: url,
                        settings: currentSettings,
                        config: cfg
                    ) { event in
                        Task { @MainActor in self.handleAITelemetryEvent(event) }
                    }
                    await MainActor.run {
                        self.applyDirectImportResult(res, providerName: cfg.provider.shortName, modeLabel: doneLabel)
                    }
                } catch {
                    await MainActor.run {
                        self.isAIPolishing = false
                        self.lastErrorIsAI = true
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func applyDirectImportResult(_ res: GeminiAIService.DirectImportRunResult, providerName: String, modeLabel: String) {
        self.isAIPolishing = false
        self.clearUndoHistory()
        self.project = res.project
        self.selectedChapterID = res.project.chapters.first?.id
        self.selectedBlockID = res.project.chapters.first?.blocks.first?.id
        self.saveCurrentProjectToHistory()
        self.refreshActiveCheckpoint()

        let imgCount = res.project.chapters.flatMap(\.blocks).filter { $0.kind == .image }.count
        let hitPct = res.totalUsage.promptTokens > 0 ? Int(Double(res.totalUsage.cacheHitTokens) / Double(res.totalUsage.promptTokens) * 100.0) : 0
        if res.isComplete {
            let msg = "\(modeLabel)完成（\(res.project.chapters.count) 章 · 插图 \(imgCount) 张 · 缓存命中 \(hitPct)%）。"
            self.appendAILog(.success, msg)
            self.flashStatus(msg)
        } else if let err = res.interruptionError {
            let savedNotice = "已保留前 \(res.completedBatches)/\(res.totalBatches) 批结果（插图 \(imgCount) 张）。"
            if case GeminiAIService.AIError.cancelled = err {
                self.flashStatus("已暂停。\(savedNotice)")
            } else {
                self.lastErrorIsAI = true
                self.errorMessage = "\(err.localizedDescription)\n\n\(savedNotice)"
                self.flashStatus(savedNotice)
            }
        }
    }

    private func runImportAIOCREnhancement(on extracted: BookProject, resumeCheckpoint: AICheckpointState? = nil) {
        let providerName = geminiConfig.provider.shortName
        if geminiConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showGeminiSettingsSheet = true
            return
        }
        geminiConfig.save()
        let cfg = geminiConfig
        beginAILiveSession(modeTitle: "墨韵精排续传工作中…")
        aiPolishTask = Task {
            let res = await GeminiAIService.runWholeBookDiff(
                project: extracted,
                mode: .importOCR,
                resumeCheckpoint: resumeCheckpoint,
                config: cfg
            ) { event in
                Task { @MainActor in self.handleAITelemetryEvent(event) }
            }
            await MainActor.run {
                self.applyWholeBookResult(res, providerName: providerName, modeLabel: "AI OCR 增强")
            }
        }
    }

    // 注：本地自动分目录已移除，全文自动分目录仅在调用 AI API 时执行

    // MARK: - Clutter Cleanup Actions

    func applyClutterDeletion(items: [ClutterCleaner.DetectedClutterItem]) {
        guard !items.isEmpty, var proj = project else { return }
        recordUndoSnapshot(actionName: "批量清理 \(items.count) 条杂乱信息")
        let blockIDsToDelete = Set(items.map(\.blockID))
        for cIdx in proj.chapters.indices {
            proj.chapters[cIdx].blocks.removeAll { blockIDsToDelete.contains($0.id) }
        }
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已清理 \(items.count) 条杂乱信息（支持点击顶部「撤回」恢复）。")
    }

    func batchCleanByCustomKeyword(keyword: String, deleteWholeBlock: Bool, onlyCurrentChapter: Bool) {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty, var proj = project else { return }
        recordUndoSnapshot(actionName: "按关键词「\(kw)」批量清理")

        var affectedCount = 0
        for cIdx in proj.chapters.indices {
            if onlyCurrentChapter && proj.chapters[cIdx].id != selectedChapterID { continue }
            if deleteWholeBlock {
                let before = proj.chapters[cIdx].blocks.count
                proj.chapters[cIdx].blocks.removeAll { $0.text.localizedCaseInsensitiveContains(kw) }
                affectedCount += (before - proj.chapters[cIdx].blocks.count)
            } else {
                for bIdx in proj.chapters[cIdx].blocks.indices {
                    let oldText = proj.chapters[cIdx].blocks[bIdx].text
                    if oldText.localizedCaseInsensitiveContains(kw) {
                        let replaced = oldText.replacingOccurrences(of: kw, with: "", options: .caseInsensitive)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        proj.chapters[cIdx].blocks[bIdx].text = replaced
                        affectedCount += 1
                    }
                }
                proj.chapters[cIdx].blocks.removeAll { $0.kind == .paragraph && $0.text.isEmpty }
            }
        }
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已按关键词「\(kw)」清理 \(affectedCount) 处内容（支持「撤回」恢复）。")
    }

    // MARK: - Cover & Custom Kaiti Font Pickers

    func applyCoverImageData(_ rawData: Data, targetEntryID: UUID? = nil, actionLabel: String = "更换封面图片") {
        let normalizedData: Data
        if let nsImg = NSImage(data: rawData),
           let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let jpeg = PDFExtractionEngine.encodeJPEG(cgImage: cgImg, maxWidth: 1200, quality: 0.88) {
            normalizedData = jpeg
        } else {
            normalizedData = rawData
        }

        let effectiveID = targetEntryID ?? project?.id
        if let curProj = project, effectiveID == curProj.id {
            recordUndoSnapshot(actionName: actionLabel)
            project?.coverImageData = normalizedData
            coverImageVault = normalizedData
            saveCurrentProjectToHistory()
        }
        if let tid = effectiveID {
            historyEntries = HistoryStore.updateProjectCover(id: tid, coverImageData: normalizedData)
        }
        flashStatus("已更新封面图片（已同步书库、编辑器与 EPUB 导出）。")
    }

    func pickCoverImage(forEntryID entryID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.title = "选择封面图片"
        var types: [UTType] = [.jpeg, .png, .heic, .tiff]
        if let webp = UTType(filenameExtension: "webp") { types.append(webp) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            applyCoverImageData(data, targetEntryID: entryID, actionLabel: "更换封面图片")
        }
    }

    func applyDroppedCoverImage(from providers: [NSItemProvider], forEntryID entryID: UUID? = nil) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url, let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                DispatchQueue.main.async {
                    self.applyCoverImageData(data, targetEntryID: entryID, actionLabel: "拖拽更换封面")
                }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data = data, NSImage(data: data) != nil else { return }
                DispatchQueue.main.async {
                    self.applyCoverImageData(data, targetEntryID: entryID, actionLabel: "拖拽更换封面")
                }
            }
            return true
        }
        return false
    }

    func openPDFCoverPagePicker(forEntryID entryID: UUID? = nil) {
        let pdfPath: String?
        let title: String
        if let eid = entryID, let entry = historyEntries.first(where: { $0.id == eid }) {
            pdfPath = entry.sourcePDFPath
            title = entry.title
        } else {
            pdfPath = project?.sourcePDFPath
            title = project?.title ?? "当前书籍"
        }
        guard let path = pdfPath, FileManager.default.fileExists(atPath: path),
              let doc = PDFDocument(url: URL(fileURLWithPath: path)), doc.pageCount > 0 else {
            errorMessage = "未找到该书的原 PDF 文件，无法截取指定页面作为封面。"
            return
        }
        pdfCoverPickerTarget = PDFCoverPickerTarget(
            id: UUID(),
            entryID: entryID ?? project?.id,
            title: title,
            pdfPath: path,
            totalPages: doc.pageCount
        )
    }

    func applyPDFPageAsCover(pdfPath: String, pageNumber: Int, targetEntryID: UUID? = nil) {
        guard FileManager.default.fileExists(atPath: pdfPath),
              let doc = PDFDocument(url: URL(fileURLWithPath: pdfPath)),
              pageNumber >= 1, pageNumber <= doc.pageCount,
              let page = doc.page(at: pageNumber - 1),
              let jpeg = PDFExtractionEngine.renderPageJPEG(page: page, maxWidth: 900, quality: 0.86) else {
            errorMessage = "无法渲染原 PDF 第 \(pageNumber) 页作为封面。"
            return
        }
        applyCoverImageData(jpeg, targetEntryID: targetEntryID, actionLabel: "截取 PDF 第 \(pageNumber) 页为封面")
    }

    func restoreDefaultCover(forEntryID entryID: UUID? = nil) {
        let pdfPath: String?
        if let eid = entryID, let entry = historyEntries.first(where: { $0.id == eid }) {
            pdfPath = entry.sourcePDFPath
        } else {
            pdfPath = project?.sourcePDFPath
        }
        guard let path = pdfPath, FileManager.default.fileExists(atPath: path) else {
            errorMessage = "未找到原 PDF 文件，无法恢复默认封面（第 1 页）。"
            return
        }
        applyPDFPageAsCover(pdfPath: path, pageNumber: 1, targetEntryID: entryID ?? project?.id)
    }

    func pickCustomBodyFont() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义正文字体文件（.ttf / .otf）"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "ttf") ?? .font,
            UTType(filenameExtension: "otf") ?? .font
        ]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            recordUndoSnapshot(actionName: "替换正文字体")
            project?.settings.customBodyFontPath = url.path
            project?.settings.customBodyFontName = url.lastPathComponent
            project?.settings.embedBodyFont = true
            saveCurrentProjectToHistory()
            flashStatus("已替换嵌入正文字体：\(url.lastPathComponent)（预览区已同步）")
        }
    }

    func resetCustomBodyFont() {
        guard project?.settings.customBodyFontPath != nil else { return }
        recordUndoSnapshot(actionName: "恢复内置思源宋体")
        project?.settings.customBodyFontPath = nil
        project?.settings.customBodyFontName = nil
        project?.settings.embedBodyFont = true
        saveCurrentProjectToHistory()
        flashStatus("正文字体已恢复为内置「思源宋体」。")
    }

    func pickCustomKaitiFont() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义楷体字体文件（.ttf / .otf）"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "ttf") ?? .font,
            UTType(filenameExtension: "otf") ?? .font
        ]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            recordUndoSnapshot(actionName: "替换嵌入楷体字体")
            project?.settings.customKaitiFontPath = url.path
            project?.settings.customKaitiFontName = url.lastPathComponent
            project?.settings.kaitiStyleMode = .embeddedFont
            project?.settings.embedKaitiFont = true
            saveCurrentProjectToHistory()
            flashStatus("已替换嵌入楷体字体：\(url.lastPathComponent)（预览区已同步）")
        }
    }

    func resetCustomKaitiFont() {
        guard project?.settings.customKaitiFontPath != nil else { return }
        recordUndoSnapshot(actionName: "恢复内置霞鹜文楷")
        project?.settings.customKaitiFontPath = nil
        project?.settings.customKaitiFontName = nil
        project?.settings.kaitiStyleMode = .embeddedFont
        project?.settings.embedKaitiFont = true
        saveCurrentProjectToHistory()
        flashStatus("楷体字体已恢复为内置「霞鹜文楷」。")
    }

    // MARK: - Chapter Operations

    func addBlankChapter() {
        guard project != nil else { return }
        recordUndoSnapshot(actionName: "新增空白章节")
        let newCh = BookChapter(
            title: "新章节 \((project?.chapters.count ?? 0) + 1)",
            level: 1,
            blocks: [ContentBlock(kind: .paragraph, text: "在此输入正文内容...")]
        )
        project?.chapters.append(newCh)
        selectedChapterID = newCh.id
        saveCurrentProjectToHistory()
    }

    func deleteChapter(id: UUID) {
        guard var proj = project, proj.chapters.count > 1 else { return }
        guard let idx = proj.chapters.firstIndex(where: { $0.id == id }) else { return }
        let title = proj.chapters[idx].title
        recordUndoSnapshot(actionName: "删除章节「\(title)」")
        proj.chapters.remove(at: idx)
        project = proj
        selectedChapterID = proj.chapters[min(idx, proj.chapters.count - 1)].id
        saveCurrentProjectToHistory()
    }

    func moveChapter(id: UUID, direction: Int) {
        guard var proj = project,
              let idx = proj.chapters.firstIndex(where: { $0.id == id }) else { return }
        let newIdx = idx + direction
        guard newIdx >= 0 && newIdx < proj.chapters.count else { return }
        recordUndoSnapshot(actionName: "调整章节顺序")
        proj.chapters.swapAt(idx, newIdx)
        project = proj
        saveCurrentProjectToHistory()
    }

    func adjustChapterLevel(id: UUID, delta: Int) {
        guard var proj = project,
              let idx = proj.chapters.firstIndex(where: { $0.id == id }) else { return }
        recordUndoSnapshot(actionName: "调整目录层级")
        proj.chapters[idx].level = max(1, min(3, proj.chapters[idx].level + delta))
        project = proj
        saveCurrentProjectToHistory()
    }

    func mergeChapterWithPrevious(id: UUID) {
        guard var proj = project,
              let idx = proj.chapters.firstIndex(where: { $0.id == id }),
              idx > 0 else { return }
        let current = proj.chapters[idx]
        recordUndoSnapshot(actionName: "合并章节「\(current.title)」")
        let merged = FootnoteEngine.mergeChaptersSafely([proj.chapters[idx - 1], current])
        proj.chapters[idx - 1].blocks = merged.blocks
        proj.chapters[idx - 1].footnotes = merged.footnotes
        proj.chapters.remove(at: idx)
        project = proj
        selectedChapterID = proj.chapters[idx - 1].id
        selectedChapterIDs = [proj.chapters[idx - 1].id]
        saveCurrentProjectToHistory()
        flashStatus("已将「\(current.title)」合并到上一章并自动重排脚注编号。")
    }

    func moveChapters(from source: IndexSet, to destination: Int) {
        guard var proj = project else { return }
        recordUndoSnapshot(actionName: "拖拽调整目录顺序")
        proj.chapters.move(fromOffsets: source, toOffset: destination)
        project = proj
        saveCurrentProjectToHistory()
    }

    func batchSetChaptersLevel(ids: Set<UUID>, level: Int) {
        guard var proj = project, !ids.isEmpty else { return }
        let clamped = max(1, min(3, level))
        recordUndoSnapshot(actionName: "批量设为 \(clamped) 级目录")
        for i in proj.chapters.indices where ids.contains(proj.chapters[i].id) {
            proj.chapters[i].level = clamped
        }
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已将所选 \(ids.count) 章设为 H\(clamped) 层级（支持 ⌘Z 撤回）。")
    }

    func batchMergeChapters(ids: Set<UUID>) {
        guard var proj = project, ids.count >= 2 else { return }
        let orderedIndices = proj.chapters.indices.filter { ids.contains(proj.chapters[$0].id) }
        guard let firstIdx = orderedIndices.first, orderedIndices.count >= 2 else { return }
        recordUndoSnapshot(actionName: "批量合并 \(orderedIndices.count) 个章节")
        let chaptersToMerge = orderedIndices.map { proj.chapters[$0] }
        let merged = FootnoteEngine.mergeChaptersSafely(chaptersToMerge)
        proj.chapters[firstIdx].blocks = merged.blocks
        proj.chapters[firstIdx].footnotes = merged.footnotes
        let removeSet = Set(orderedIndices.dropFirst())
        proj.chapters = proj.chapters.enumerated().filter { !removeSet.contains($0.offset) }.map(\.element)
        let survivorID = proj.chapters[firstIdx].id
        project = proj
        selectedChapterID = survivorID
        selectedChapterIDs = [survivorID]
        saveCurrentProjectToHistory()
        flashStatus("已将 \(orderedIndices.count) 个章节合并为「\(proj.chapters[firstIdx].title)」并重排脚注（支持 ⌘Z 撤回）。")
    }

    func batchDeleteChapters(ids: Set<UUID>) {
        guard var proj = project, !ids.isEmpty else { return }
        let remaining = proj.chapters.filter { !ids.contains($0.id) }
        guard !remaining.isEmpty else {
            flashStatus("至少需保留 1 个章节，无法全部删除。")
            return
        }
        let deletedCount = proj.chapters.count - remaining.count
        recordUndoSnapshot(actionName: "批量删除 \(deletedCount) 个章节")
        proj.chapters = remaining
        project = proj
        let nextID = remaining.first?.id
        selectedChapterID = nextID
        selectedChapterIDs = nextID.map { [$0] } ?? []
        saveCurrentProjectToHistory()
        flashStatus("已删除所选 \(deletedCount) 个章节（支持 ⌘Z 撤回）。")
    }

    @discardableResult
    func batchFindAndReplace(
        find: String,
        replace: String,
        caseInsensitive: Bool,
        useRegex: Bool,
        includeFootnotes: Bool,
        includeChapterTitles: Bool,
        onlyCurrentChapter: Bool
    ) -> Int {
        guard var proj = project, !find.isEmpty else { return 0 }
        let regex: NSRegularExpression? = useRegex
            ? (try? NSRegularExpression(pattern: find, options: caseInsensitive ? [.caseInsensitive] : []))
            : nil
        if useRegex && regex == nil { return 0 }

        func applyReplace(_ input: String) -> (String, Int) {
            if let rx = regex {
                let range = NSRange(input.startIndex..., in: input)
                let count = rx.numberOfMatches(in: input, range: range)
                guard count > 0 else { return (input, 0) }
                let out = rx.stringByReplacingMatches(in: input, range: range, withTemplate: replace)
                return (out, count)
            } else {
                let opts: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
                var count = 0
                var searchRange = input.startIndex..<input.endIndex
                while let r = input.range(of: find, options: opts, range: searchRange) {
                    count += 1
                    searchRange = r.upperBound..<input.endIndex
                }
                guard count > 0 else { return (input, 0) }
                return (input.replacingOccurrences(of: find, with: replace, options: opts), count)
            }
        }

        var totalReplaced = 0
        recordUndoSnapshot(actionName: "批量替换「\(find)」→「\(replace)」")
        for cIdx in proj.chapters.indices {
            if onlyCurrentChapter && proj.chapters[cIdx].id != selectedChapterID { continue }
            if includeChapterTitles {
                let (t, c) = applyReplace(proj.chapters[cIdx].title)
                if c > 0 { proj.chapters[cIdx].title = t; totalReplaced += c }
            }
            for bIdx in proj.chapters[cIdx].blocks.indices {
                guard proj.chapters[cIdx].blocks[bIdx].kind != .image && proj.chapters[cIdx].blocks[bIdx].kind != .divider else { continue }
                let (txt, c) = applyReplace(proj.chapters[cIdx].blocks[bIdx].text)
                if c > 0 { proj.chapters[cIdx].blocks[bIdx].text = txt; totalReplaced += c }
            }
            if includeFootnotes {
                for fIdx in proj.chapters[cIdx].footnotes.indices {
                    let (fnTxt, c) = applyReplace(proj.chapters[cIdx].footnotes[fIdx].text)
                    if c > 0 { proj.chapters[cIdx].footnotes[fIdx].text = fnTxt; totalReplaced += c }
                }
            }
        }
        if totalReplaced > 0 {
            project = proj
            saveCurrentProjectToHistory()
            flashStatus("批量替换完成：共替换 \(totalReplaced) 处（支持 ⌘Z 撤回）。")
        }
        return totalReplaced
    }

    // MARK: - Block Operations

    func updateBlockKind(blockID: UUID, kind: BlockKind) {
        guard let cIdx = selectedChapterIndex,
              let bIdx = project?.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }) else { return }
        guard project?.chapters[cIdx].blocks[bIdx].kind != kind else { return }
        recordUndoSnapshot(actionName: "切换段落样式为「\(kind.rawValue)」")
        project?.chapters[cIdx].blocks[bIdx].kind = kind
        project?.chapters[cIdx].blocks[bIdx].autoTagNote = nil
    }

    func mergeBlockWithNext(blockID: UUID) {
        guard let cIdx = selectedChapterIndex,
              let blocks = project?.chapters[cIdx].blocks,
              let bIdx = blocks.firstIndex(where: { $0.id == blockID }),
              bIdx + 1 < blocks.count else { return }
        recordUndoSnapshot(actionName: "合并相邻段落")
        let nextBlock = blocks[bIdx + 1]
        let merged = PDFExtractionEngine.joinLineTexts(blocks[bIdx].text, nextBlock.text)
        project?.chapters[cIdx].blocks[bIdx].text = merged
        project?.chapters[cIdx].blocks.remove(at: bIdx + 1)
        flashStatus("已与下一段无缝合并。")
    }

    func splitChapterAtBlock(blockID: UUID) {
        guard var proj = project,
              let cIdx = selectedChapterIndex,
              let bIdx = proj.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }),
              bIdx > 0 else { return }
        recordUndoSnapshot(actionName: "拆分新章节")
        let splitBlock = proj.chapters[cIdx].blocks[bIdx]
        let remainingBlocks = Array(proj.chapters[cIdx].blocks[(bIdx + 1)...])
        let newTitle: String
        let newBlocks: [ContentBlock]
        if splitBlock.kind == .heading1 || splitBlock.kind == .heading2 || splitBlock.kind == .heading3 || splitBlock.text.count < 36 {
            newTitle = splitBlock.text
            newBlocks = remainingBlocks
        } else {
            newTitle = "拆分新章"
            newBlocks = [splitBlock] + remainingBlocks
        }
        let firstBlocks = Array(proj.chapters[cIdx].blocks[0..<bIdx])
        let partitioned = FootnoteEngine.partitionAndRenumberAfterSplit(
            firstBlocks: firstBlocks,
            secondBlocks: newBlocks,
            originalFootnotes: proj.chapters[cIdx].footnotes
        )
        proj.chapters[cIdx].blocks = partitioned.firstBlocks
        proj.chapters[cIdx].footnotes = partitioned.firstFootnotes
        let newChapter = BookChapter(
            title: newTitle,
            level: proj.chapters[cIdx].level,
            blocks: partitioned.secondBlocks,
            footnotes: partitioned.secondFootnotes
        )
        proj.chapters.insert(newChapter, at: cIdx + 1)
        project = proj
        selectedChapterID = newChapter.id
        saveCurrentProjectToHistory()
        flashStatus("已在此处拆分为新章节「\(newTitle)」，并自动按章从 1 重排脚注。")
    }

    func convertBlockToFootnote(blockID: UUID) {
        guard var proj = project,
              let cIdx = selectedChapterIndex,
              let bIdx = proj.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }) else { return }
        recordUndoSnapshot(actionName: "段落转为弹窗脚注")
        let blk = proj.chapters[cIdx].blocks[bIdx]
        let raw = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextMarker = "\(proj.chapters[cIdx].footnotes.count + 1)"
        let item: FootnoteItem
        if let parsed = PDFExtractionEngine.matchFootnoteStart(raw) {
            item = FootnoteItem(marker: parsed.marker, text: parsed.rest, sourcePage: blk.sourcePage)
        } else {
            item = FootnoteItem(marker: nextMarker, text: raw, sourcePage: blk.sourcePage)
        }
        proj.chapters[cIdx].footnotes.append(item)
        proj.chapters[cIdx].blocks.remove(at: bIdx)
        proj.chapters[cIdx] = FootnoteEngine.renumberChapter(proj.chapters[cIdx]).chapter
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已将该段落转为本章弹窗脚注并自动重排编号。")
    }

    func deleteBlock(blockID: UUID) {
        guard let cIdx = selectedChapterIndex,
              let bIdx = project?.chapters[cIdx].blocks.firstIndex(where: { $0.id == blockID }) else { return }
        recordUndoSnapshot(actionName: "删除段落")
        project?.chapters[cIdx].blocks.remove(at: bIdx)
    }

    func insertBlockAfter(blockID: UUID?, kind: BlockKind = .paragraph) {
        guard let cIdx = selectedChapterIndex else { return }
        recordUndoSnapshot(actionName: "插入\(kind.rawValue)")
        let newBlock = ContentBlock(kind: kind, text: kind == .divider ? "" : "新段落内容...")
        if let bid = blockID, let bIdx = project?.chapters[cIdx].blocks.firstIndex(where: { $0.id == bid }) {
            project?.chapters[cIdx].blocks.insert(newBlock, at: bIdx + 1)
        } else {
            project?.chapters[cIdx].blocks.append(newBlock)
        }
        selectedBlockID = newBlock.id
    }

    func addFootnoteToCurrentChapter() {
        guard var proj = project, let cIdx = selectedChapterIndex else { return }
        recordUndoSnapshot(actionName: "新增脚注")
        let num = proj.chapters[cIdx].footnotes.count + 1
        proj.chapters[cIdx].footnotes.append(FootnoteItem(marker: "\(num)", text: "请在此输入注释内容..."))
        proj.chapters[cIdx] = FootnoteEngine.renumberChapter(proj.chapters[cIdx]).chapter
        project = proj
        saveCurrentProjectToHistory()
    }

    func deleteFootnote(id: UUID) {
        guard var proj = project, let cIdx = selectedChapterIndex else { return }
        recordUndoSnapshot(actionName: "删除脚注")
        proj.chapters[cIdx].footnotes.removeAll(where: { $0.id == id })
        proj.chapters[cIdx] = FootnoteEngine.renumberChapter(proj.chapters[cIdx]).chapter
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已删除该脚注并自动重排本章编号。")
    }

    func mergeFootnoteWithPrevious(id: UUID) {
        guard var proj = project,
              let cIdx = selectedChapterIndex,
              let fIdx = proj.chapters[cIdx].footnotes.firstIndex(where: { $0.id == id }),
              fIdx > 0 else { return }
        recordUndoSnapshot(actionName: "合并跨页脚注到上一条")
        let current = proj.chapters[cIdx].footnotes[fIdx]
        let prevMarker = proj.chapters[cIdx].footnotes[fIdx - 1].marker
        proj.chapters[cIdx].footnotes[fIdx - 1].text = PDFExtractionEngine.joinLineTexts(
            proj.chapters[cIdx].footnotes[fIdx - 1].text,
            current.text
        )
        let strayToken = "[[fn:\(current.marker)]]"
        for bIdx in proj.chapters[cIdx].blocks.indices {
            if proj.chapters[cIdx].blocks[bIdx].text.contains(strayToken) {
                proj.chapters[cIdx].blocks[bIdx].text = proj.chapters[cIdx].blocks[bIdx].text.replacingOccurrences(of: strayToken, with: "")
            }
        }
        proj.chapters[cIdx].footnotes.remove(at: fIdx)
        proj.chapters[cIdx] = FootnoteEngine.renumberChapter(proj.chapters[cIdx]).chapter
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("已合并到脚注 [\(prevMarker)] 并自动重排本章编号（支持 ⌘Z 撤回）。")
    }

    // MARK: - Smart Batch Polish Actions

    func batchSmartJoinCurrentChapter() {
        guard var proj = project, let cIdx = selectedChapterIndex else { return }
        recordUndoSnapshot(actionName: "合并本章断行与跨页断句")
        let (stitched, mergeCount) = TextFidelityEngine.stitchBrokenParagraphs(proj.chapters[cIdx].blocks)
        proj.chapters[cIdx].blocks = stitched
        project = proj
        saveCurrentProjectToHistory()
        if mergeCount > 0 {
            flashStatus("智能断行修复完成：本章合并了 \(mergeCount) 处句中/跨页错断段落（支持 ⌘Z 撤回）。")
        } else {
            flashStatus("本章未检测到明显的句中/跨页错断段落。")
        }
    }

    func batchSmartJoinWholeBook() {
        guard var proj = project else { return }
        recordUndoSnapshot(actionName: "合并全书断行与跨页断句")
        var totalMerged = 0
        for cIdx in proj.chapters.indices {
            let (stitched, count) = TextFidelityEngine.stitchBrokenParagraphs(proj.chapters[cIdx].blocks)
            proj.chapters[cIdx].blocks = stitched
            totalMerged += count
        }
        project = proj
        saveCurrentProjectToHistory()
        if totalMerged > 0 {
            flashStatus("全书智能断行修复完成：共合并了 \(totalMerged) 处句中/跨页错断段落（支持 ⌘Z 撤回）。")
        } else {
            flashStatus("全书未检测到明显的句中/跨页错断段落。")
        }
    }

    func batchReflowParagraphs3to4Sentences(wholeBook: Bool) {
        guard var proj = project else { return }
        if wholeBook {
            recordUndoSnapshot(actionName: "全书 3–4 句智能分段")
            var totalSplit = 0
            var totalCreated = 0
            for cIdx in proj.chapters.indices {
                let res = TextFidelityEngine.reflowBlocksTo3to4Sentences(proj.chapters[cIdx].blocks)
                proj.chapters[cIdx].blocks = res.blocks
                totalSplit += res.splitSourceCount
                totalCreated += res.createdCount
            }
            project = proj
            saveCurrentProjectToHistory()
            if totalSplit > 0 {
                flashStatus("全书智能分段完成：将 \(totalSplit) 处长段拆分为 \(totalCreated) 个 3–4 句自然段（引号内完整保留，支持 ⌘Z 撤回）。")
            } else {
                flashStatus("全书各段均已不超过 4 句（或受引号保护），无需拆分。")
            }
        } else {
            guard let cIdx = selectedChapterIndex else { return }
            recordUndoSnapshot(actionName: "本章 3–4 句智能分段")
            let res = TextFidelityEngine.reflowBlocksTo3to4Sentences(proj.chapters[cIdx].blocks)
            proj.chapters[cIdx].blocks = res.blocks
            project = proj
            saveCurrentProjectToHistory()
            if res.splitSourceCount > 0 {
                flashStatus("本章智能分段完成：将 \(res.splitSourceCount) 处长段拆分为 \(res.createdCount) 个 3–4 句自然段（引号内完整保留，支持 ⌘Z 撤回）。")
            } else {
                flashStatus("本章各段均已不超过 4 句（或受引号保护），无需拆分。")
            }
        }
    }

    func batchAutoTagKaitiInCurrentChapter() {
        runUpgradedKaitiDetection(wholeBook: false)
    }

    func batchAutoTagKaitiWholeBook() {
        runUpgradedKaitiDetection(wholeBook: true)
    }

    private func runUpgradedKaitiDetection(wholeBook: Bool) {
        guard var proj = project else { return }
        let targetIndices: [Int]
        if wholeBook {
            targetIndices = Array(proj.chapters.indices)
        } else if let cIdx = selectedChapterIndex {
            targetIndices = [cIdx]
        } else {
            return
        }

        recordUndoSnapshot(actionName: wholeBook ? "全书精准识别楷体/仿宋" : "本章精准识别楷体/仿宋")
        let pdfURL = proj.sourcePDFPath.map { URL(fileURLWithPath: $0) }
        var localTagged = 0
        var clearedStale = 0

        for cIdx in targetIndices {
            let res = applyLocalKaitiDetection(to: &proj.chapters[cIdx].blocks, pdfURL: pdfURL)
            localTagged += res.newlyTagged
            clearedStale += res.clearedStale
        }
        project = proj
        saveCurrentProjectToHistory()

        // Check if there are gray-zone "疑似楷/仿宋" candidates and DeepSeek/text AI key is configured
        let grayCount = targetIndices.reduce(0) { sum, cIdx in
            sum + proj.chapters[cIdx].blocks.filter { $0.kind == .paragraph && $0.autoTagNote == "疑似楷/仿宋" }.count
        }
        if grayCount > 0 && geminiConfig.hasTextKey {
            geminiConfig.save()
            let cfg = geminiConfig
            let chaptersSnapshot = proj.chapters
            beginAILiveSession(modeTitle: wholeBook ? "AI 复核全书疑似楷体/仿宋…" : "AI 复核本章疑似楷体/仿宋…")
            aiLiveStats.totalBatches = targetIndices.count
            aiLiveStats.currentStepText = "本地 V2 初筛已完成（标楷 \(localTagged) 处），正在复核 \(grayCount) 处灰色边界段…"
            appendAILog(.info, "仅将 \(grayCount) 处灰色边界段（附前文引出语）发给 \(cfg.provider.shortName) 复核，未通过者自动清掉「疑似」标签。")

            aiPolishTask = Task {
                var updatedChapters = chaptersSnapshot
                var totalConfirmed = 0
                var totalCleared = clearedStale
                var totalUsage = AITokenUsage()

                for (step, cIdx) in targetIndices.enumerated() {
                    if Task.isCancelled { break }
                    let hasGray = updatedChapters[cIdx].blocks.contains { $0.kind == .paragraph && $0.autoTagNote == "疑似楷/仿宋" }
                    if hasGray {
                        let chTitle = updatedChapters[cIdx].title
                        await MainActor.run {
                            self.aiLiveStats.currentStepText = "正在复核「\(chTitle)」疑似楷体段（\(step + 1)/\(targetIndices.count)）…"
                        }
                        let review = await LocalFontClassifier.reviewGrayZoneCandidatesWithAI(
                            blocks: updatedChapters[cIdx].blocks,
                            config: cfg
                        )
                        updatedChapters[cIdx].blocks = review.blocks
                        totalConfirmed += review.confirmedCount
                        totalCleared += review.clearedCount
                        totalUsage.promptTokens += review.usage.promptTokens
                        totalUsage.cacheHitTokens += review.usage.cacheHitTokens
                        totalUsage.completionTokens += review.usage.completionTokens
                    }
                    await MainActor.run {
                        self.aiLiveStats.completedBatches = step + 1
                        self.aiLiveStats.kaitiTagged = localTagged + totalConfirmed
                        self.aiLiveStats.promptTokens = totalUsage.promptTokens
                        self.aiLiveStats.cacheHitTokens = totalUsage.cacheHitTokens
                        self.aiLiveStats.completionTokens = totalUsage.completionTokens
                    }
                }

                await MainActor.run {
                    self.isAIPolishing = false
                    self.project?.chapters = updatedChapters
                    self.saveCurrentProjectToHistory()
                    let msg = "楷体/仿宋精准识别完成：本地标楷 \(localTagged) 处，AI 复核确认 \(totalConfirmed) 处，自动清理误标/疑似 \(totalCleared) 处（输出 \(totalUsage.completionTokens) Token，支持 ⌘Z 撤回）。"
                    self.appendAILog(.success, msg)
                    self.flashStatus(msg)
                }
            }
        } else {
            let scope = wholeBook ? "全书" : "本章"
            let clearNote = clearedStale > 0 ? "，已清理 \(clearedStale) 处旧疑似误标" : ""
            flashStatus("\(scope)楷体/仿宋识别完成：新标记 \(localTagged) 处\(clearNote)（0 Token，支持 ⌘Z 撤回）。")
        }
    }

    private func applyLocalKaitiDetection(to blocks: inout [ContentBlock], pdfURL: URL?) -> (newlyTagged: Int, clearedStale: Int) {
        let beforeKaiti = blocks.filter(\.kind.isKaiti).count
        var clearedStale = 0

        // Clear stale old "疑似楷/仿宋" tags so re-running cleans up false positives cleanly
        for i in blocks.indices where blocks[i].kind == .paragraph && blocks[i].autoTagNote == "疑似楷/仿宋" {
            blocks[i].autoTagNote = nil
            blocks[i].hasLayoutQuoteSignal = false
            clearedStale += 1
        }

        // 1. Run V2 LocalFontClassifier per page (native PDF font metadata OR legacy cue screening)
        if let pdfURL = pdfURL, FileManager.default.fileExists(atPath: pdfURL.path) {
            let pages = Set(blocks.map(\.sourcePage))
            for p in pages where p >= 1 {
                let indices = blocks.indices.filter { blocks[$0].sourcePage == p }
                guard !indices.isEmpty else { continue }
                let sub = indices.map { blocks[$0] }
                let enriched = LocalFontClassifier.enrichPageBlocks(blocks: sub, pageNum: p, pdfURL: pdfURL, layoutBoxes: [])
                for (offset, origIdx) in indices.enumerated() where offset < enriched.count {
                    blocks[origIdx] = enriched[offset]
                }
            }
        } else {
            // Even without source PDF on disk, run lead-in + quote/letter screening
            for i in blocks.indices where blocks[i].kind == .paragraph {
                let trimmed = blocks[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 20 else { continue }
                let prevText = i > 0 ? blocks[i - 1].text : ""
                if PDFExtractionEngine.looksLikeLetter(trimmed) {
                    blocks[i].kind = .kaitiLetter
                    blocks[i].autoTagNote = "本地识别书信"
                } else if LocalFontClassifier.hasPrecedingQuoteLeadIn(prevText) && trimmed.count >= 24 {
                    blocks[i].hasLayoutQuoteSignal = true
                    blocks[i].autoTagNote = "疑似楷/仿宋"
                } else if trimmed.count >= 45 && ((trimmed.hasPrefix("“") && trimmed.hasSuffix("”")) || (trimmed.hasPrefix("「") && trimmed.hasSuffix("」")) || (trimmed.hasPrefix("『") && trimmed.hasSuffix("』"))) {
                    blocks[i].hasLayoutQuoteSignal = true
                    blocks[i].autoTagNote = "疑似楷/仿宋"
                }
            }
        }

        let afterKaiti = blocks.filter(\.kind.isKaiti).count
        return (max(0, afterKaiti - beforeKaiti), clearedStale)
    }

    func batchExtractFootnotesInCurrentChapter() {
        guard var proj = project, let cIdx = selectedChapterIndex else { return }
        recordUndoSnapshot(actionName: "批量提取本章脚注")
        var remaining: [ContentBlock] = []
        var extracted = 0
        for block in proj.chapters[cIdx].blocks {
            if block.kind == .paragraph, let parsed = PDFExtractionEngine.matchFootnoteStart(block.text) {
                proj.chapters[cIdx].footnotes.append(FootnoteItem(marker: parsed.marker, text: parsed.rest, sourcePage: block.sourcePage))
                extracted += 1
            } else {
                remaining.append(block)
            }
        }
        proj.chapters[cIdx].blocks = remaining
        proj.chapters[cIdx] = FootnoteEngine.renumberChapter(proj.chapters[cIdx]).chapter
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("脚注提取完成：共将 \(extracted) 条注释移入本章 Kindle 弹窗脚注区并从 1 重排号。")
    }

    func renumberFootnotes(wholeBook: Bool) {
        guard var proj = project else { return }
        if wholeBook {
            recordUndoSnapshot(actionName: "按章重排全书脚注编号")
            var totalMatched = 0
            var totalUnanchored = 0
            for cIdx in proj.chapters.indices {
                let res = FootnoteEngine.renumberChapter(proj.chapters[cIdx])
                proj.chapters[cIdx] = res.chapter
                totalMatched += res.matchedCount
                totalUnanchored += res.unanchoredFootnoteIDs.count
            }
            let post = TextFidelityEngine.postProcessChapters(proj.chapters)
            proj.chapters = post.chapters
            proj.qualityIssues = post.issues
            project = proj
            saveCurrentProjectToHistory()
            let unanchoredHint = totalUnanchored > 0 ? "（另有 \(totalUnanchored) 条未锚定，可点「AI 补定位」自动插入正文）" : ""
            flashStatus("全书脚注已按章从 1 重新排号：成功配对 \(totalMatched) 条\(unanchoredHint)。")
        } else {
            guard let cIdx = selectedChapterIndex else { return }
            recordUndoSnapshot(actionName: "按章重排本章脚注编号")
            let res = FootnoteEngine.renumberChapter(proj.chapters[cIdx])
            proj.chapters[cIdx] = res.chapter
            project = proj
            saveCurrentProjectToHistory()
            let unanchoredHint = res.unanchoredFootnoteIDs.isEmpty ? "" : "（另有 \(res.unanchoredFootnoteIDs.count) 条未锚定，可点「AI 补定位」）"
            flashStatus("本章脚注已从 1 重新排号：成功配对 \(res.matchedCount) 条\(unanchoredHint)。")
        }
    }

    func locateMissingFootnoteAnchorsWithAI(wholeBook: Bool) {
        guard let proj = project else { return }
        guard geminiConfig.hasTextKey else {
            preferredAPISettingsTab = 1
            showGeminiSettingsSheet = true
            flashStatus("请先在「文本精排 AI」页签配置 API Key，即可对漏扫上标的脚注执行 AI 语义定位。")
            return
        }
        geminiConfig.save()
        let cfg = geminiConfig

        let targetIndices: [Int]
        if wholeBook {
            targetIndices = proj.chapters.indices.filter { !FootnoteEngine.unanchoredFootnoteIDs(in: proj.chapters[$0]).isEmpty }
        } else if let cIdx = selectedChapterIndex {
            targetIndices = FootnoteEngine.unanchoredFootnoteIDs(in: proj.chapters[cIdx]).isEmpty ? [] : [cIdx]
        } else {
            targetIndices = []
        }

        if targetIndices.isEmpty {
            flashStatus(wholeBook ? "全书所有脚注均已在正文中精准锚定，无需 AI 补定位。" : "本章所有脚注均已精准锚定，无需 AI 补定位。")
            return
        }

        let totalMissing = targetIndices.reduce(0) { $0 + FootnoteEngine.unanchoredFootnoteIDs(in: proj.chapters[$1]).count }
        beginAILiveSession(modeTitle: wholeBook ? "AI 补定位全书漏锚脚注…" : "AI 补定位本章漏锚脚注…")
        aiLiveStats.totalBatches = targetIndices.count
        aiLiveStats.currentStepText = "共发现 \(totalMissing) 条漏锚脚注（涉及 \(targetIndices.count) 章），正在按页语义定位…"
        appendAILog(.info, "仅对 \(totalMissing) 条漏锚脚注所在页调用 \(cfg.provider.shortName) 精准定位，其余已锚定页面 0 Token 跳过。")

        let chaptersSnapshot = proj.chapters
        aiPolishTask = Task {
            var updatedChapters = chaptersSnapshot
            var totalRescued = 0
            var totalUsage = AITokenUsage()

            for (step, cIdx) in targetIndices.enumerated() {
                if Task.isCancelled { break }
                let chTitle = updatedChapters[cIdx].title
                await MainActor.run {
                    self.aiLiveStats.currentStepText = "正在定位「\(chTitle)」漏锚脚注（\(step + 1)/\(targetIndices.count)）…"
                }
                let res = await FootnoteEngine.locateMissingAnchorsWithAI(in: updatedChapters[cIdx], config: cfg)
                updatedChapters[cIdx] = res.chapter
                totalRescued += res.anchoredCount
                totalUsage.promptTokens += res.usage.promptTokens
                totalUsage.cacheHitTokens += res.usage.cacheHitTokens
                totalUsage.completionTokens += res.usage.completionTokens

                await MainActor.run {
                    self.aiLiveStats.completedBatches = step + 1
                    self.aiLiveStats.footnotesPaired += res.anchoredCount
                    self.aiLiveStats.promptTokens = totalUsage.promptTokens
                    self.aiLiveStats.cacheHitTokens = totalUsage.cacheHitTokens
                    self.aiLiveStats.completionTokens = totalUsage.completionTokens
                    self.appendAILog(.success, "「\(chTitle)」补定位 \(res.anchoredCount) 条并从 1 重排号。")
                }
            }

            await MainActor.run {
                self.isAIPolishing = false
                self.recordUndoSnapshot(actionName: "AI 补定位漏锚脚注并按章重排")
                let post = TextFidelityEngine.postProcessChapters(updatedChapters)
                self.project?.chapters = post.chapters
                self.project?.qualityIssues = post.issues
                self.saveCurrentProjectToHistory()
                let msg = "漏锚补定位完成：共精准插入 \(totalRescued) 条脚注并按章从 1 重排号（消耗输出 \(totalUsage.completionTokens) Token，支持 ⌘Z 撤回）。"
                self.appendAILog(.success, msg)
                self.flashStatus(msg)
            }
        }
    }

    // MARK: - Checkpoint & Live AI Telemetry Helpers

    func refreshActiveCheckpoint() {
        guard let proj = project else {
            activeCheckpoint = nil
            activeDualCheckpoint = nil
            return
        }
        if let cp = AICheckpointStore.load(for: proj.id), !cp.isComplete {
            activeCheckpoint = cp
        } else {
            activeCheckpoint = nil
        }
        if let path = proj.sourcePDFPath,
           let dcp = DualModelCheckpointStore.load(for: URL(fileURLWithPath: path)),
           !dcp.isComplete {
            activeDualCheckpoint = dcp
        } else {
            activeDualCheckpoint = nil
        }
    }

    func discardActiveCheckpoint() {
        if let pid = project?.id { AICheckpointStore.clear(for: pid) }
        if let path = project?.sourcePDFPath { DualModelCheckpointStore.clear(for: URL(fileURLWithPath: path)) }
        activeCheckpoint = nil
        activeDualCheckpoint = nil
        flashStatus("已清除未完成的 AI 断点缓存。")
    }

    func resumeCheckpointTask() {
        if let dcp = activeDualCheckpoint {
            let pdfURL = URL(fileURLWithPath: dcp.pdfPath)
            if FileManager.default.fileExists(atPath: pdfURL.path) {
                startPDFImport(from: pdfURL, mode: .aiDualModelPipeline)
                return
            }
        }
        guard let proj = project, let cp = activeCheckpoint else { return }
        if cp.modeRaw == GeminiAIService.ExecutionMode.importOCR.rawValue {
            runImportAIOCREnhancement(on: proj, resumeCheckpoint: cp)
        } else if cp.modeRaw == GeminiAIService.ExecutionMode.singleChapter.rawValue,
                  let cid = cp.targetChapterID,
                  proj.chapters.contains(where: { $0.id == cid }) {
            selectedChapterID = cid
            aiPolishCurrentChapter(resumeCheckpoint: cp)
        } else {
            aiPolishWholeBook(resumeCheckpoint: cp)
        }
    }

    private func beginAILiveSession(modeTitle: String) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        aiLiveLogs.removeAll()
        aiLiveStats = AILiveStats(
            modeTitle: modeTitle,
            providerAndModel: "\(geminiConfig.provider.shortName) · \(geminiConfig.modelName)",
            concurrency: max(1, min(5, geminiConfig.concurrencyLimit)),
            startedAt: Date(),
            lastActivityAt: Date(),
            currentStepText: "正在初始化..."
        )
        isAIPolishing = true
    }

    private func appendAILog(_ level: AILogEntry.Level, _ message: String, isVerbose: Bool = false) {
        aiLiveLogs.append(AILogEntry(level: level, message: message, isVerbose: isVerbose))
    }

    private func handleAITelemetryEvent(_ event: AITelemetryEvent) {
        switch event {
        case .started(let totalBatches, let totalChars, let resumedCompleted, let concurrency):
            aiLiveStats.totalBatches = totalBatches
            aiLiveStats.totalChars = totalChars
            aiLiveStats.completedBatches = resumedCompleted
            aiLiveStats.concurrency = concurrency
            let charSuffix = totalChars > 0 ? "（\(totalChars) 字）" : ""
            aiLiveStats.currentStepText = resumedCompleted > 0
                ? "断点续传：跳过已完成 \(resumedCompleted) 批，继续处理剩余 \(totalBatches - resumedCompleted) 批..."
                : "共 \(totalBatches) 批\(charSuffix)，首批预热缓存后 \(concurrency) 路并发..."
            appendAILog(.info, "任务启动：共 \(totalBatches) 批\(charSuffix)，\(concurrency) 路并发。", isVerbose: false)

        case .batchSending(let idx, let total, let pageRange, let charCount, let isWarmup):
            if charCount > 0 {
                aiLiveStats.totalChars = max(aiLiveStats.totalChars, aiLiveStats.processedChars + charCount)
            }
            let tag = isWarmup ? "[预热] " : ""
            aiLiveStats.currentStepText = "\(tag)正在精排第 \(idx) / \(total) 批（\(pageRange)）..."
            appendAILog(.send, "\(tag)发送第 \(idx)/\(total) 批（\(pageRange)，\(charCount) 字）→ \(geminiConfig.provider.shortName)", isVerbose: true)

        case .batchSucceeded(let idx, let total, let durationSec, let addedChars, let newChapters, let removedClutter, let kaitiAdded, let footnotesAdded, let fixesApplied, let mergesApplied, let chapterTitles, let usage):
            aiLiveStats.completedBatches += 1
            aiLiveStats.processedChars += addedChars
            aiLiveStats.chaptersDetected += newChapters
            aiLiveStats.clutterRemoved += removedClutter
            aiLiveStats.kaitiTagged += kaitiAdded
            aiLiveStats.footnotesPaired += footnotesAdded
            aiLiveStats.promptTokens += usage.promptTokens
            aiLiveStats.cacheHitTokens += usage.cacheHitTokens
            aiLiveStats.completionTokens += usage.completionTokens
            aiLiveStats.lastActivityAt = Date()

            let durStr = String(format: "%.1fs", durationSec)
            var parts: [String] = []
            if mergesApplied > 0 { parts.append("合断行 \(mergesApplied)") }
            if fixesApplied > 0 { parts.append("纠错 \(fixesApplied)") }
            if removedClutter > 0 { parts.append("删杂余 \(removedClutter)") }
            if newChapters > 0 { parts.append("分章：\(chapterTitles.joined(separator: "、"))") }
            if kaitiAdded > 0 { parts.append("楷体 \(kaitiAdded)") }
            if footnotesAdded > 0 { parts.append("弹窗注 \(footnotesAdded)") }
            if parts.isEmpty { parts.append("正文完好") }
            let hitPct = usage.promptTokens > 0 ? Int(Double(usage.cacheHitTokens) / Double(usage.promptTokens) * 100.0) : 0
            let cacheTag = usage.promptTokens > 0 ? " · 缓存命中 \(hitPct)%" : ""
            let summary = "第 \(idx)/\(total) 批完成（\(durStr)\(cacheTag)）：" + parts.joined(separator: "，")
            aiLiveStats.currentStepText = summary
            appendAILog(.success, summary, isVerbose: false)

        case .batchRetrying(let idx, let attempt, let reason):
            aiLiveStats.retriedBatches += 1
            aiLiveStats.lastActivityAt = Date()
            aiLiveStats.currentStepText = "第 \(idx) 批触发第 \(attempt) 次自动重试..."
            appendAILog(.warning, "第 \(idx) 批第 \(attempt) 次重试：\(reason)", isVerbose: false)

        case .info(let msg):
            aiLiveStats.currentStepText = msg
            aiLiveStats.lastActivityAt = Date()
            let isMilestone = msg.contains("完成") || msg.contains("断点续传") || msg.contains("自动切换") || msg.contains("实时同步接力") || msg.contains("重试")
            appendAILog(.info, msg, isVerbose: !isMilestone)
        }
    }

    // MARK: - AI Polishing Actions (Diff/Patch + Checkpoint Resume)

    func cancelAIPolish() {
        aiPolishTask?.cancel()
        aiPolishTask = nil
        appendAILog(.warning, "正在暂停并保存已完成批次的成果...")
    }

    // MARK: - Workbench AI Chat Instruction Execution

    func cancelAIChatTask() {
        aiChatTask?.cancel()
        aiChatTask = nil
        isAIChatBusy = false
        aiChatProgressText = ""
    }

    func submitAIChatInstruction() {
        let instruction = aiChatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !isAIChatBusy, let proj = project else { return }

        if !geminiConfig.hasTextKey {
            preferredAPISettingsTab = 1
            showGeminiSettingsSheet = true
            flashStatus("请先在「文本精排 AI」页签配置 API Key 后再使用 AI 对话修改。")
            return
        }
        geminiConfig.save()
        let cfg = geminiConfig
        let recentHistory = Array(aiChatMessages.suffix(4))

        // Smart Intent Auto-Routing: if user asks to reorganize TOC/whole-book structure while in wholeBookText, route straight to ultra-fast global bookStructure!
        var effectiveScope = aiChatScope
        if effectiveScope == .wholeBookText && GeminiAIService.isBookStructureInstruction(instruction) {
            effectiveScope = .bookStructure
        }

        aiChatInput = ""
        aiChatMessages.append(AIChatMessage(role: .user, scopeLabel: effectiveScope.rawValue, text: instruction))
        isAIChatBusy = true
        aiChatProgressText = "正在发送给 \(cfg.provider.shortName)..."

        switch effectiveScope {
        case .bookStructure:
            aiChatProgressText = "正在全局扫描全书目录与结构（单次极速调用）..."
            aiChatTask = Task {
                do {
                    let (updatedProj, summary, usage) = try await GeminiAIService.runBookStructureInstruction(
                        project: proj,
                        instruction: instruction,
                        recentHistory: recentHistory,
                        config: cfg
                    )
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.recordUndoSnapshot(actionName: "AI 重构全书目录")
                        self.project = updatedProj
                        if let curID = self.selectedChapterID, !updatedProj.chapters.contains(where: { $0.id == curID }) {
                            self.selectedChapterID = updatedProj.chapters.first?.id
                        } else if self.selectedChapterID == nil {
                            self.selectedChapterID = updatedProj.chapters.first?.id
                        }
                        self.saveCurrentProjectToHistory()
                        let reply = "\(summary)（输出 \(usage.completionTokens)t · 支持 ⌘Z 撤回）"
                        self.aiChatMessages.append(AIChatMessage(role: .assistant, scopeLabel: effectiveScope.rawValue, text: reply))
                        self.flashStatus(reply)
                    }
                } catch {
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.aiChatMessages.append(AIChatMessage(role: .error, scopeLabel: effectiveScope.rawValue, text: error.localizedDescription))
                    }
                }
            }

        case .selectedBlock:
            guard let cIdx = selectedChapterIndex,
                  let bid = selectedBlockID,
                  let bIdx = proj.chapters[cIdx].blocks.firstIndex(where: { $0.id == bid }) else {
                isAIChatBusy = false
                aiChatProgressText = ""
                aiChatMessages.append(AIChatMessage(role: .error, scopeLabel: effectiveScope.rawValue, text: "请先点击选中一个文字段落，或切换作用范围。"))
                return
            }
            let targetChapterID = proj.chapters[cIdx].id
            let targetBlock = proj.chapters[cIdx].blocks[bIdx]
            aiChatTask = Task {
                do {
                    let (res, usage) = try await GeminiAIService.runSingleBlockInstruction(
                        block: targetBlock,
                        instruction: instruction,
                        recentHistory: recentHistory,
                        config: cfg
                    )
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        guard let curCIdx = self.project?.chapters.firstIndex(where: { $0.id == targetChapterID }),
                              let curBIdx = self.project?.chapters[curCIdx].blocks.firstIndex(where: { $0.id == bid }) else { return }

                        self.recordUndoSnapshot(actionName: "AI 修改段落")
                        let act = (res.action ?? "update").lowercased()
                        if act == "delete" {
                            self.project?.chapters[curCIdx].blocks.remove(at: curBIdx)
                        } else if act == "converttofootnote" {
                            self.convertBlockToFootnote(blockID: bid)
                        } else if act == "update" {
                            if let newText = res.text?.trimmingCharacters(in: .whitespacesAndNewlines), !newText.isEmpty {
                                self.project?.chapters[curCIdx].blocks[curBIdx].text = TextFidelityEngine.cleanPaddleLaTeXFootnotes(newText)
                            }
                            if let newKind = GeminiAIService.mapBlockKindString(res.kind) {
                                self.project?.chapters[curCIdx].blocks[curBIdx].kind = newKind
                            }
                            self.project?.chapters[curCIdx].blocks[curBIdx].autoTagNote = "\(cfg.provider.shortName) 对话修改"
                        }
                        self.saveCurrentProjectToHistory()
                        let reply = (res.reply?.isEmpty == false ? res.reply! : "已完成段落修改") + "（输出 \(usage.completionTokens)t，支持 ⌘Z 撤回）"
                        self.aiChatMessages.append(AIChatMessage(role: .assistant, scopeLabel: effectiveScope.rawValue, text: reply))
                        self.flashStatus(reply)
                    }
                } catch {
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.aiChatMessages.append(AIChatMessage(role: .error, scopeLabel: effectiveScope.rawValue, text: error.localizedDescription))
                    }
                }
            }

        case .currentChapter:
            guard let chapter = currentChapter else {
                isAIChatBusy = false
                aiChatProgressText = ""
                return
            }
            let targetChapterID = chapter.id
            aiChatTask = Task {
                do {
                    let outcome = try await GeminiAIService.runCustomChapterInstruction(
                        chapter: chapter,
                        instruction: instruction,
                        recentHistory: recentHistory,
                        config: cfg,
                        onProgress: { msg in
                            Task { @MainActor in self.aiChatProgressText = msg }
                        }
                    )
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        guard let curCIdx = self.project?.chapters.firstIndex(where: { $0.id == targetChapterID }) else { return }
                        self.recordUndoSnapshot(actionName: "AI 指令修改「\(chapter.title)」")
                        if outcome.resultingChapters.count == 1, let single = outcome.resultingChapters.first {
                            self.project?.chapters[curCIdx] = single
                        } else if !outcome.resultingChapters.isEmpty {
                            self.project?.chapters.replaceSubrange(curCIdx...curCIdx, with: outcome.resultingChapters)
                            self.selectedChapterID = outcome.resultingChapters.first?.id
                        }
                        self.saveCurrentProjectToHistory()
                        let reply = "\(outcome.summary)（输出 \(outcome.usage.completionTokens)t，支持 ⌘Z 撤回）"
                        self.aiChatMessages.append(AIChatMessage(role: .assistant, scopeLabel: effectiveScope.rawValue, text: reply))
                        self.flashStatus(reply)
                    }
                } catch {
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.aiChatMessages.append(AIChatMessage(role: .error, scopeLabel: effectiveScope.rawValue, text: error.localizedDescription))
                    }
                }
            }

        case .wholeBookText:
            let chaptersSnapshot = proj.chapters
            let concurrency = max(1, min(4, cfg.concurrencyLimit))
            aiChatProgressText = "并发处理全书 \(chaptersSnapshot.count) 章（\(concurrency) 路加速）..."
            aiChatTask = Task {
                do {
                    var resultsByIdx: [Int: GeminiAIService.ChapterInstructionOutcome] = [:]
                    var doneCount = 0

                    try await withThrowingTaskGroup(of: (Int, GeminiAIService.ChapterInstructionOutcome).self) { group in
                        var nextIdx = 0
                        let initial = min(concurrency, chaptersSnapshot.count)

                        func enqueue(_ i: Int) {
                            let ch = chaptersSnapshot[i]
                            group.addTask {
                                let out = try await GeminiAIService.runCustomChapterInstruction(
                                    chapter: ch,
                                    instruction: instruction,
                                    recentHistory: recentHistory,
                                    config: cfg,
                                    onProgress: { _ in }
                                )
                                return (i, out)
                            }
                        }

                        for _ in 0..<initial {
                            enqueue(nextIdx)
                            nextIdx += 1
                        }

                        while let (i, out) = try await group.next() {
                            resultsByIdx[i] = out
                            doneCount += 1
                            await MainActor.run {
                                self.aiChatProgressText = "全书并发执行中：已完成 \(doneCount)/\(chaptersSnapshot.count) 章..."
                            }
                            if nextIdx < chaptersSnapshot.count {
                                enqueue(nextIdx)
                                nextIdx += 1
                            }
                        }
                    }

                    var rebuiltChapters: [BookChapter] = []
                    var totalOutTokens = 0
                    var modifiedChapters = 0
                    for i in 0..<chaptersSnapshot.count {
                        if let out = resultsByIdx[i] {
                            totalOutTokens += out.usage.completionTokens
                            if out.resultingChapters.count != 1 || out.resultingChapters[0] != chaptersSnapshot[i] {
                                modifiedChapters += 1
                            }
                            rebuiltChapters.append(contentsOf: out.resultingChapters)
                        } else {
                            rebuiltChapters.append(chaptersSnapshot[i])
                        }
                    }

                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.recordUndoSnapshot(actionName: "AI 全书正文指令修改")
                        self.project?.chapters = rebuiltChapters
                        if let curID = self.selectedChapterID, !rebuiltChapters.contains(where: { $0.id == curID }) {
                            self.selectedChapterID = rebuiltChapters.first?.id
                        }
                        self.saveCurrentProjectToHistory()
                        let reply = "全书 \(chaptersSnapshot.count) 章并发执行完毕，共更新 \(modifiedChapters) 章（输出 \(totalOutTokens)t，支持 ⌘Z 撤回）。"
                        self.aiChatMessages.append(AIChatMessage(role: .assistant, scopeLabel: effectiveScope.rawValue, text: reply))
                        self.flashStatus(reply)
                    }
                } catch {
                    await MainActor.run {
                        self.isAIChatBusy = false
                        self.aiChatProgressText = ""
                        self.aiChatMessages.append(AIChatMessage(role: .error, scopeLabel: effectiveScope.rawValue, text: error.localizedDescription))
                    }
                }
            }
        }
    }

    func rerunQualityAudit() {
        guard var proj = project else { return }
        let post = TextFidelityEngine.postProcessChapters(proj.chapters)
        proj.chapters = post.chapters
        proj.qualityIssues = post.issues
        project = proj
        saveCurrentProjectToHistory()
        flashStatus("校对检测完成（\(post.issues.count) 项）。")
    }

    func jumpToQualityIssue(_ issue: QualityIssue) {
        guard let proj = project else { return }
        if let cid = issue.chapterID, proj.chapters.contains(where: { $0.id == cid }) {
            selectedChapterID = cid
            if let bid = issue.blockID { selectedBlockID = bid }
        } else if let bid = issue.blockID {
            for ch in proj.chapters where ch.blocks.contains(where: { $0.id == bid }) {
                selectedChapterID = ch.id
                selectedBlockID = bid
                break
            }
        }
    }

    private func applyWholeBookResult(_ res: GeminiAIService.WholeBookRunResult, providerName: String, modeLabel: String) {
        self.isAIPolishing = false
        if res.completedBatches > 0 {
            self.recordUndoSnapshot(actionName: "\(providerName) \(modeLabel)（已完 \(res.completedBatches)/\(res.totalBatches) 批）")
            self.project?.chapters = res.chapters
            self.project?.qualityIssues = res.qualityIssues
            self.selectedChapterID = res.chapters.first?.id
            self.selectedBlockID = res.chapters.first?.blocks.first?.id
            self.saveCurrentProjectToHistory()
        }
        self.refreshActiveCheckpoint()

        let hitPct = res.totalUsage.promptTokens > 0 ? Int(Double(res.totalUsage.cacheHitTokens) / Double(res.totalUsage.promptTokens) * 100.0) : 0
        if res.isComplete {
            let msg = "\(providerName) \(modeLabel)全部完成（\(res.totalBatches) 批 · 缓存命中 \(hitPct)% · 输出仅 \(res.totalUsage.completionTokens) Token）：划分 \(res.chapters.count) 章，标楷体 \(res.kaitiTaggedCount) 处，弹窗注 \(res.footnoteCount) 条，删杂余 \(res.clutterRemovedCount) 处。"
            self.appendAILog(.success, msg)
            self.flashStatus(msg)
        } else {
            let savedNotice = "已安全应用并保存前 \(res.completedBatches)/\(res.totalBatches) 批成果（零浪费），随时点顶部「断点续传」接着跑剩余 \(max(0, res.totalBatches - res.completedBatches)) 批。"
            if let err = res.interruptionError {
                if case GeminiAIService.AIError.cancelled = err {
                    self.appendAILog(.warning, "已暂停。\(savedNotice)")
                    self.flashStatus("任务已暂停。\(savedNotice)")
                } else {
                    self.appendAILog(.error, "中途遇到错误：\(err.localizedDescription)")
                    self.flashStatus(savedNotice)
                    self.lastErrorIsAI = true
                    self.errorMessage = "\(err.localizedDescription)\n\n\(savedNotice)"
                }
            } else {
                self.flashStatus(savedNotice)
            }
        }
    }

    func aiPolishCurrentChapter(resumeCheckpoint: AICheckpointState? = nil) {
        guard let proj = project, let chapter = currentChapter else { return }
        let targetChapterID = chapter.id
        let providerName = geminiConfig.provider.shortName
        if geminiConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showGeminiSettingsSheet = true
            flashStatus("请先配置 \(providerName) API Key 后再启动 AI 精修。")
            return
        }
        geminiConfig.save()
        let cfg = geminiConfig
        beginAILiveSession(modeTitle: "正在精修当前章「\(chapter.title)」…")

        aiPolishTask = Task {
            let result = await GeminiAIService.runSingleChapterDiff(
                projectID: proj.id,
                chapter: chapter,
                resumeCheckpoint: resumeCheckpoint,
                config: cfg
            ) { event in
                Task { @MainActor in
                    self.handleAITelemetryEvent(event)
                }
            }
            await MainActor.run {
                self.isAIPolishing = false
                if result.completedBatches > 0,
                   let targetIdx = self.project?.chapters.firstIndex(where: { $0.id == targetChapterID }) {
                    self.recordUndoSnapshot(actionName: "\(providerName) 精修「\(chapter.title)」")
                    self.project?.chapters[targetIdx].blocks = result.blocks
                    self.project?.chapters[targetIdx].footnotes = result.footnotes
                    self.selectedBlockID = result.blocks.first?.id
                    self.saveCurrentProjectToHistory()
                }
                self.refreshActiveCheckpoint()
                let hitPct = result.totalUsage.promptTokens > 0 ? Int(Double(result.totalUsage.cacheHitTokens) / Double(result.totalUsage.promptTokens) * 100.0) : 0
                if result.isComplete {
                    let msg = "\(providerName) 本章精修完成（缓存命中 \(hitPct)% · 输出 \(result.totalUsage.completionTokens) Token）：楷体 \(result.kaitiTaggedCount) 处，弹窗脚注 \(result.footnoteCount) 条（支持 ⌘Z 撤回）。"
                    self.appendAILog(.success, msg)
                    self.flashStatus(msg)
                } else if let err = result.interruptionError {
                    let savedNotice = "已保存前 \(result.completedBatches)/\(result.totalBatches) 批成果，可随时点「断点续传」继续。"
                    if case GeminiAIService.AIError.cancelled = err {
                        self.flashStatus("已暂停。\(savedNotice)")
                    } else {
                        self.appendAILog(.error, err.localizedDescription)
                        self.lastErrorIsAI = true
                        self.errorMessage = "\(err.localizedDescription)\n\n\(savedNotice)"
                    }
                }
            }
        }
    }

    func aiPolishWholeBook(resumeCheckpoint: AICheckpointState? = nil) {
        guard let proj = project, !proj.chapters.isEmpty else { return }
        let providerName = geminiConfig.provider.shortName
        if geminiConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showGeminiSettingsSheet = true
            flashStatus("请先配置 \(providerName) API Key 后再启动全文 AI 精修。")
            return
        }
        geminiConfig.save()
        let cfg = geminiConfig
        beginAILiveSession(modeTitle: "全书精排工作中…")

        aiPolishTask = Task {
            let res = await GeminiAIService.runWholeBookDiff(
                project: proj,
                mode: .wholeBook,
                resumeCheckpoint: resumeCheckpoint,
                config: cfg
            ) { event in
                Task { @MainActor in
                    self.handleAITelemetryEvent(event)
                }
            }
            await MainActor.run {
                self.applyWholeBookResult(res, providerName: providerName, modeLabel: "全文差异精修")
            }
        }
    }

    // MARK: - Export EPUB

    func exportEPUBPanel() {
        guard let proj = project else { return }
        let panel = NSSavePanel()
        panel.title = "导出 Kindle 精排 EPUB"
        panel.allowedContentTypes = [UTType(filenameExtension: "epub") ?? .data]
        let safeName = proj.title.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeName).epub"
        if panel.runModal() == .OK, let destURL = panel.url {
            let willSubset = proj.settings.subsetEmbeddedFonts && (proj.settings.embedBodyFont || proj.settings.embedKaitiFont)
            flashStatus(willSubset ? "正在按本书汉字智能裁剪并嵌入字体，打包 EPUB…" : "正在打包 EPUB…")
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try EPUBExporter.export(project: proj, to: destURL)
                    DispatchQueue.main.async {
                        self.saveCurrentProjectToHistory(exportedEPUBPath: destURL.path)
                        let sizeStr = ByteCountFormatter.string(fromByteCount: result.fileSizeBytes, countStyle: .file)
                        let fontInfo = result.embeddedFontSummary.map { " · 字体：\($0)" } ?? ""
                        var msg = "导出成功！已保存为「\(destURL.lastPathComponent)」（\(sizeStr)\(fontInfo)）。"
                        if !result.warnings.isEmpty {
                            msg += " 注意：" + result.warnings.joined(separator: " ")
                        }
                        self.flashStatus(msg)
                        NSWorkspace.shared.activateFileViewerSelecting([destURL])
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    // MARK: - Batch Repair Existing EPUB Fonts for Kindle / WeChat Read / Apple Books

    func repairExistingEPUBsPanel() {
        guard !isRepairingEPUBs else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要批量修复字体与 Kindle 楷体样式的旧 EPUB（支持多选）"
        panel.allowedContentTypes = [UTType(filenameExtension: "epub") ?? .data]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let urls = panel.urls
        let activeSettings = project?.settings ?? TypesettingSettings()
        isRepairingEPUBs = true
        errorMessage = nil
        flashStatus("正在批量修复 \(urls.count) 本旧 EPUB 的 Kindle 嵌入字体与楷体样式…")

        DispatchQueue.global(qos: .userInitiated).async {
            let summary = EPUBFontRepairEngine.repairBatch(urls: urls, settings: activeSettings)
            DispatchQueue.main.async {
                self.isRepairingEPUBs = false
                if !summary.succeeded.isEmpty {
                    let outURLs = summary.succeeded.map(\.outputURL)
                    NSWorkspace.shared.activateFileViewerSelecting(outURLs)
                }
                if summary.failed.isEmpty {
                    let firstInfo = summary.succeeded.first?.fontSummary ?? ""
                    let extra = firstInfo.isEmpty ? "" : "（\(firstInfo)）"
                    self.flashStatus("批量修复完成：成功升级 \(summary.succeeded.count) 本 EPUB，已另存为「_精排字体.epub」\(extra)。")
                } else {
                    let failList = summary.failed.map { "\($0.url.lastPathComponent)：\($0.reason)" }.joined(separator: "；")
                    self.flashStatus("批量修复完成：成功 \(summary.succeeded.count) 本，失败 \(summary.failed.count) 本。")
                    self.errorMessage = "部分旧 EPUB 修复失败：\(failList)"
                }
            }
        }
    }

    func flashStatus(_ message: String) {
        statusBannerMessage = message
    }
}
