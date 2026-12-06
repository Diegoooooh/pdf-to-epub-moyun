import Foundation
import PDFKit

extension GeminiAIService {

    struct DirectImportRunResult {
        let project: BookProject
        let completedBatches: Int
        let totalBatches: Int
        let totalUsage: AITokenUsage
        let isComplete: Bool
        let interruptionError: Error?
        let hasSavedDualCheckpoint: Bool
    }

    // MARK: - Dual-API Real-Time Producer-Consumer Pipeline
    // Stage 1 (Producer): Baidu PaddleOCR (sub-PDF async jobs with auto-image download) OR Vision LLM
    // Stage 2 (Consumer): Text Polish AI (e.g. DeepSeek) immediately refines arriving chunks in real time
    //                     with Diff/Patch + Zero-Rewrite Guard + Layout Style Guard + Atomic Disk Checkpointing!

    private struct OCRProducedChunk: Sendable {
        let chunkIndex: Int // 1-based
        let pageStart: Int
        let pageEnd: Int
        let blocks: [ContentBlock]
        let footnotes: [FootnoteItem]
        let textPages: Int
        let ocrPages: Int
        let ocrUsage: AITokenUsage
    }

    private struct VisionPageJSON: Decodable {
        struct BlockItem: Decodable {
            let kind: String?
            let text: String?
            let level: Int?
        }
        struct FootnoteEntry: Decodable {
            let marker: String?
            let text: String?
        }
        let blocks: [BlockItem]?
        let footnotes: [FootnoteEntry]?
        let isPureIllustration: Bool?
    }

    private static let visionOCRSystemPrompt = """
    你是严格受限的中文学术书视觉 OCR 识别器。请忠实逐字识别图片中的正文，跳过页眉、页脚、独立页码与水印。
    【铁律】
    - 严禁改写、润色、压缩或删减任何虚词（特别是「的、地、得、了、着」）。
    - 严格输出单个合法 JSON 对象：
    {
      "isPureIllustration": false,
      "blocks": [
        {"kind": "chapter|heading|paragraph|quote|letter|caption", "level": 1, "text": "完整段落文本"}
      ],
      "footnotes": [
        {"marker": "1", "text": "注释正文"}
      ]
    }
    规则：
    1. 若该页主要是整页插图/图版/表格，设 isPureIllustration 为 true，仅提取图注。
    2. 独立大章标题用 kind="chapter"；小节标题用 kind="heading"；原版式有整体缩进或楷体/仿宋小字的引文用 kind="quote"；书信尺牍用 kind="letter"；图注表注用 kind="caption"。
    3. 正文引用脚注处保留 [[fn:编号]]，并在 footnotes 数组中列出该页全部页底注释（绝不丢弃注释）。
    """

    private actor DualPipelineCoordinator {
        var checkpoint: DualModelCheckpointState
        var usage: AITokenUsage
        var firstError: Error? = nil

        init(checkpoint: DualModelCheckpointState) {
            self.checkpoint = checkpoint
            self.usage = AITokenUsage(
                promptTokens: checkpoint.totalPromptTokens,
                cacheHitTokens: checkpoint.totalCacheHitTokens,
                completionTokens: checkpoint.totalCompletionTokens
            )
        }

        func recordCompletedChunk(_ output: DualChunkOutput, addUsage: AITokenUsage) {
            checkpoint.completedChunks[output.chunkIndex] = output
            usage.promptTokens += addUsage.promptTokens
            usage.cacheHitTokens += addUsage.cacheHitTokens
            usage.completionTokens += addUsage.completionTokens
            checkpoint.totalPromptTokens = usage.promptTokens
            checkpoint.totalCacheHitTokens = usage.cacheHitTokens
            checkpoint.totalCompletionTokens = usage.completionTokens
            checkpoint.updatedAt = Date()
            DualModelCheckpointStore.save(checkpoint)
        }

        func recordError(_ err: Error) {
            if firstError == nil { firstError = err }
        }

        func hasError() -> Bool { firstError != nil }

        func snapshot() -> (checkpoint: DualModelCheckpointState, usage: AITokenUsage, error: Error?) {
            (checkpoint, usage, firstError)
        }
    }

    static func runDualModelPipeline(
        pdfURL: URL,
        settings: TypesettingSettings,
        config: GeminiAPIConfig,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async throws -> DirectImportRunResult {
        let isPaddle = (config.ocrServiceType == .baiduPaddleOCR)
        if isPaddle {
            guard config.hasPaddleToken else { throw PaddleOCRService.PaddleError.missingToken }
        } else {
            guard config.hasVisionKey else { throw AIError.missingAPIKey("视觉 OCR 模型") }
        }

        let visionCfg = config.buildVisionAPIConfig()
        let useTextPolishStage = config.hasTextKey
        let (document, baseProject) = try PDFExtractionEngine.extractDocumentHeader(from: pdfURL, settings: settings)
        let totalPages = document.pageCount
        let pagesPerChunk = isPaddle ? max(1, min(100, config.paddlePagesPerChunk)) : 4
        let totalChunks = max(1, Int(ceil(Double(totalPages) / Double(pagesPerChunk))))
        let paddleConcurrency = max(1, min(3, config.paddleJobConcurrency))
        let visionConcurrency = max(1, min(5, config.visionConcurrencyLimit))
        let textConcurrency = max(1, min(5, config.concurrencyLimit))

        // Load or initialize persistent Dual-API Checkpoint
        let pdfKey = DualModelCheckpointStore.makePDFKey(for: pdfURL)
        let initialCP: DualModelCheckpointState
        if let existing = DualModelCheckpointStore.load(for: pdfURL),
           existing.totalPages == totalPages,
           existing.totalChunks == totalChunks {
            initialCP = existing
        } else {
            initialCP = DualModelCheckpointState(
                pdfKey: pdfKey,
                pdfPath: pdfURL.path,
                totalPages: totalPages,
                totalChunks: totalChunks,
                completedChunks: [:],
                totalPromptTokens: 0,
                totalCacheHitTokens: 0,
                totalCompletionTokens: 0,
                updatedAt: Date()
            )
        }

        let resumedCount = initialCP.completedCount
        onEvent(.started(totalBatches: totalChunks, totalChars: 0, resumedCompleted: resumedCount, concurrency: useTextPolishStage ? textConcurrency : paddleConcurrency))
        if resumedCount > 0 {
            onEvent(.info("断点续传：跳过已完成 \(resumedCount)/\(totalChunks) 段，继续处理剩余 \(totalChunks - resumedCount) 段。"))
        }

        let ocrLabel = isPaddle ? "百度 PaddleOCR（\(config.paddleModel)，每段 \(pagesPerChunk) 页，\(paddleConcurrency) 路并发）" : "视觉 OCR（\(visionCfg.modelName)）"
        let stageDesc = useTextPolishStage
            ? "实时同步接力：\(ocrLabel) → 文本精排（\(config.provider.shortName) · \(config.modelName)）"
            : "单阶段云端 OCR：\(ocrLabel)（未配置文本模型，直接输出结构化排版）"
        onEvent(.info(stageDesc))

        let coordinator = DualPipelineCoordinator(checkpoint: initialCP)
        let pendingChunkIndices = (1...totalChunks).filter { initialCP.completedChunks[$0] == nil }

        // Producer (Stage 1: PaddleOCR sub-PDF jobs OR Vision LLM) -> AsyncStream -> Consumer (Stage 2: Text Polish AI)
        let stream = AsyncStream<OCRProducedChunk> { continuation in
            let producerTask = Task.detached(priority: .userInitiated) {
                if isPaddle {
                    // Concurrent PaddleOCR sub-PDF producer (up to paddleConcurrency jobs in flight simultaneously!)
                    await withTaskGroup(of: (Int, Result<OCRProducedChunk, Error>).self) { group in
                        var nextPos = 0
                        let initialLaunch = min(paddleConcurrency, pendingChunkIndices.count)

                        func enqueue(_ chunkIdx: Int) {
                            let startIdx = (chunkIdx - 1) * pagesPerChunk
                            let endIdx = min(totalPages, startIdx + pagesPerChunk)
                            group.addTask {
                                do {
                                    let res = try await PaddleOCRService.processSubPDF(
                                        pdfURL: pdfURL,
                                        totalPages: totalPages,
                                        startIdx: startIdx,
                                        endIdx: endIdx,
                                        config: config,
                                        onStatus: { msg in
                                            if !Task.isCancelled { onEvent(.info(msg)) }
                                        }
                                    )
                                    // Deterministic idempotent local OCR pre-cleaning + cross-page broken paragraph stitching BEFORE AI
                                    var preCleaned = res.blocks.map { blk -> ContentBlock in
                                        guard blk.kind != .image && blk.kind != .table && blk.kind != .divider else { return blk }
                                        var copy = blk
                                        copy.text = TextFidelityEngine.deterministicCleanOCRText(blk.text)
                                        return copy
                                    }
                                    let (noHeaders, removedHF) = TextFidelityEngine.removeRepeatingPageHeadersFooters(preCleaned)
                                    let (enNormalized, _) = TextFidelityEngine.normalizeEnglishBookBlocks(noHeaders)
                                    let (stitched, mergedBreaks) = TextFidelityEngine.stitchBrokenParagraphs(enNormalized)
                                    preCleaned = stitched
                                    let chunk = OCRProducedChunk(
                                        chunkIndex: chunkIdx,
                                        pageStart: startIdx + 1,
                                        pageEnd: endIdx,
                                        blocks: preCleaned,
                                        footnotes: res.footnotes,
                                        textPages: 0,
                                        ocrPages: res.parsedPages > 0 ? res.parsedPages : (endIdx - startIdx),
                                        ocrUsage: AITokenUsage()
                                    )
                                    let cleanNote = (removedHF > 0 || mergedBreaks > 0) ? "（本地去页眉 \(removedHF) · 缝合断句 \(mergedBreaks)）" : ""
                                    let fnNote = res.footnotes.isEmpty ? "" : "，脚注 \(res.footnotes.count) 条"
                                    if !Task.isCancelled {
                                        onEvent(.info("[PaddleOCR P.\(startIdx + 1)–P.\(endIdx)] 完成：\(preCleaned.count) 段，插图 \(res.imageCount) 张\(fnNote)\(cleanNote) → 立即送入精排"))
                                    }
                                    return (chunkIdx, .success(chunk))
                                } catch {
                                    return (chunkIdx, .failure(error))
                                }
                            }
                        }

                        for _ in 0..<initialLaunch {
                            enqueue(pendingChunkIndices[nextPos])
                            nextPos += 1
                        }

                        while let (_, outcome) = await group.next() {
                            let hasErrBefore = await coordinator.hasError()
                            if Task.isCancelled || hasErrBefore {
                                group.cancelAll()
                                break
                            }
                            switch outcome {
                            case .success(let chunk):
                                continuation.yield(chunk)
                            case .failure(let err):
                                await coordinator.recordError(err)
                                group.cancelAll()
                            }
                            let hasErrAfter = await coordinator.hasError()
                            if nextPos < pendingChunkIndices.count && !hasErrAfter && !Task.isCancelled {
                                enqueue(pendingChunkIndices[nextPos])
                                nextPos += 1
                            }
                        }
                    }
                } else {
                    for chunkIdx in pendingChunkIndices {
                        let hasErr = await coordinator.hasError()
                        if Task.isCancelled || hasErr { break }
                        let startIdx = (chunkIdx - 1) * pagesPerChunk
                        let endIdx = min(totalPages, startIdx + pagesPerChunk)
                        onEvent(.info("[视觉 OCR] 第 \(chunkIdx)/\(totalChunks) 批（P.\(startIdx + 1)–P.\(endIdx)）开始识图..."))
                        do {
                            let ocrChunk = try await runVisionOCRForChunk(
                                document: document,
                                chunkIndex: chunkIdx,
                                startIdx: startIdx,
                                endIdx: endIdx,
                                settings: settings,
                                visionConfig: visionCfg,
                                visionConcurrency: visionConcurrency,
                                onEvent: onEvent
                            )
                            continuation.yield(ocrChunk)
                        } catch {
                            await coordinator.recordError(error)
                            break
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                producerTask.cancel()
            }
        }

        // Consumer (Stage 2: Strictly Ordered Contiguous 10-15 Page Window Batching — NEVER scrambles order!)
        var warmupDone = false
        var lastChunkTailText: String? = nil
        let shouldCoalesceMinimal = useTextPolishStage && (config.textPolishTokenMode == .minimalStructure)
        let targetOrderedBatchPages = 12
        var readyChunksByIndex: [Int: OCRProducedChunk] = [:]
        var nextPendingCursor = 0
        var orderedPendingChunks: [OCRProducedChunk] = []
        var orderedPendingPages = 0

        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0

            func dispatchOrderedBatch(_ chunksToRun: [OCRProducedChunk]) async {
                guard !chunksToRun.isEmpty else { return }
                let ordered = chunksToRun.sorted { $0.chunkIndex < $1.chunkIndex }
                if !warmupDone {
                    warmupDone = true
                    await runTextPolishStageForChunkGroup(
                        chunks: ordered,
                        totalChunks: totalChunks,
                        isWarmup: true,
                        textConfig: config,
                        coordinator: coordinator,
                        onEvent: onEvent
                    )
                } else {
                    while inFlight >= textConcurrency {
                        _ = await group.next()
                        inFlight -= 1
                    }
                    inFlight += 1
                    group.addTask {
                        await runTextPolishStageForChunkGroup(
                            chunks: ordered,
                            totalChunks: totalChunks,
                            isWarmup: false,
                            textConfig: config,
                            coordinator: coordinator,
                            onEvent: onEvent
                        )
                    }
                }
            }

            func processOrderedChunk(_ ocrChunk: OCRProducedChunk) async {
                let ctxBefore = lastChunkTailText
                lastChunkTailText = ocrChunk.blocks
                    .last(where: { $0.kind != .image && $0.kind != .table && $0.kind != .divider })?
                    .text

                if !useTextPolishStage {
                    let finalBlocks = config.enableFootnoteExtraction ? ocrChunk.blocks : FootnoteEngine.stripAllFootnotes(from: ocrChunk.blocks)
                    let finalFns = config.enableFootnoteExtraction ? ocrChunk.footnotes : []
                    let out = DualChunkOutput(
                        chunkIndex: ocrChunk.chunkIndex,
                        blocks: finalBlocks,
                        chapterSplits: extractChapterSplitsFromOCRBlocks(finalBlocks),
                        footnotes: [:],
                        rawFootnotes: finalFns,
                        fidelityIssues: [],
                        textPages: ocrChunk.textPages,
                        ocrPages: ocrChunk.ocrPages
                    )
                    await coordinator.recordCompletedChunk(out, addUsage: ocrChunk.ocrUsage)
                    let chars = finalBlocks.reduce(0) { $0 + $1.text.count }
                    onEvent(.batchSucceeded(
                        batchIndex: ocrChunk.chunkIndex,
                        totalBatches: totalChunks,
                        durationSec: 0.1,
                        addedChars: chars,
                        newChapters: out.chapterSplits.count,
                        removedClutter: 0,
                        kaitiAdded: finalBlocks.filter(\.kind.isKaiti).count,
                        footnotesAdded: finalFns.count,
                        fixesApplied: 0,
                        mergesApplied: 0,
                        chapterTitles: [],
                        usage: ocrChunk.ocrUsage
                    ))
                    return
                }

                if shouldCoalesceMinimal {
                    orderedPendingChunks.append(ocrChunk)
                    orderedPendingPages += max(1, ocrChunk.pageEnd - ocrChunk.pageStart + 1)
                    if orderedPendingPages >= targetOrderedBatchPages {
                        let batch = orderedPendingChunks
                        orderedPendingChunks = []
                        orderedPendingPages = 0
                        await dispatchOrderedBatch(batch)
                    }
                    return
                }

                if !warmupDone {
                    warmupDone = true
                    await runTextPolishStageForChunk(
                        ocrChunk: ocrChunk,
                        contextBefore: ctxBefore,
                        totalChunks: totalChunks,
                        isWarmup: true,
                        textConfig: config,
                        coordinator: coordinator,
                        onEvent: onEvent
                    )
                } else {
                    while inFlight >= textConcurrency {
                        _ = await group.next()
                        inFlight -= 1
                    }
                    inFlight += 1
                    group.addTask {
                        await runTextPolishStageForChunk(
                            ocrChunk: ocrChunk,
                            contextBefore: ctxBefore,
                            totalChunks: totalChunks,
                            isWarmup: false,
                            textConfig: config,
                            coordinator: coordinator,
                            onEvent: onEvent
                        )
                    }
                }
            }

            // Reorder buffer: hold out-of-order concurrent OCR chunks until earlier pages arrive, then drain strictly sequentially!
            for await arrivedChunk in stream {
                if await coordinator.hasError() || Task.isCancelled { break }
                readyChunksByIndex[arrivedChunk.chunkIndex] = arrivedChunk

                while nextPendingCursor < pendingChunkIndices.count {
                    let expectedIdx = pendingChunkIndices[nextPendingCursor]
                    guard let nextOrdered = readyChunksByIndex.removeValue(forKey: expectedIdx) else { break }
                    nextPendingCursor += 1
                    await processOrderedChunk(nextOrdered)
                }
            }

            // Drain any remaining buffered chunks in strict ascending chunkIndex order (only if not cancelled/errored)
            let hasErrAtEnd = await coordinator.hasError()
            if !hasErrAtEnd && !Task.isCancelled {
                for key in readyChunksByIndex.keys.sorted() {
                    if let leftover = readyChunksByIndex.removeValue(forKey: key) {
                        await processOrderedChunk(leftover)
                    }
                }
                if !orderedPendingChunks.isEmpty {
                    let tailBatch = orderedPendingChunks
                    orderedPendingChunks = []
                    orderedPendingPages = 0
                    await dispatchOrderedBatch(tailBatch)
                }
            }

            while await group.next() != nil {
                inFlight -= 1
            }
        }

        let (finalCP, totalUsage, runError) = await coordinator.snapshot()
        let isComplete = (finalCP.completedCount >= totalChunks) && (runError == nil)

        // Assemble book from ALL completed chunks in strict page order (preserving every completed batch on pause/error!)
        // Use page-scoped FootnoteItems so per-page ①②③ / [1][2] NEVER overwrite each other across pages!
        var project = baseProject
        var chapters: [BookChapter] = []
        var currentTitle = "前言 / 卷首"
        var currentLevel = 1
        var currentBlocks: [ContentBlock] = []
        var currentChapterRawFootnotes: [FootnoteItem] = []
        var allFidelityIssues: [QualityIssue] = []
        var totalTextPages = 0
        var totalOCRPages = 0

        func flushChapter() {
            guard !currentBlocks.isEmpty || !currentChapterRawFootnotes.isEmpty else { return }
            if config.enableFootnoteExtraction {
                let rawCh = BookChapter(title: currentTitle, level: currentLevel, blocks: currentBlocks, footnotes: currentChapterRawFootnotes)
                let renumbered = FootnoteEngine.renumberChapter(rawCh).chapter
                chapters.append(renumbered)
            } else {
                let stripped = FootnoteEngine.stripAllFootnotes(from: currentBlocks)
                chapters.append(BookChapter(title: currentTitle, level: currentLevel, blocks: stripped, footnotes: []))
            }
            currentBlocks = []
            currentChapterRawFootnotes = []
        }

        for idx in 1...totalChunks {
            guard let item = finalCP.completedChunks[idx] else { continue }
            totalTextPages += item.textPages
            totalOCRPages += item.ocrPages
            allFidelityIssues.append(contentsOf: item.fidelityIssues)

            // Collect all footnotes from this chunk (skipped completely if user turned off "识别脚注")
            var chunkFootnotes: [FootnoteItem] = config.enableFootnoteExtraction ? item.rawFootnotes : []
            if config.enableFootnoteExtraction {
                for (k, v) in item.footnotes.sorted(by: { $0.key < $1.key }) {
                    let cleanMarker = k.replacingOccurrences(of: #"^(?:b\d+_|c\d+_raw_|orig_)"#, with: "", options: .regularExpression)
                    if !chunkFootnotes.contains(where: { $0.text == v }) {
                        chunkFootnotes.append(FootnoteItem(marker: cleanMarker, text: v, sourcePage: nil))
                    }
                }
            }

            // If this chunk contains chapter splits, partition chunkFootnotes by page range across splits!
            let splitIndices = item.chapterSplits.keys.sorted()
            if splitIndices.isEmpty {
                currentBlocks.append(contentsOf: item.blocks)
                currentChapterRawFootnotes.append(contentsOf: chunkFootnotes)
            } else {
                var remainingChunkFns = chunkFootnotes
                for (localIdx, blk) in item.blocks.enumerated() {
                    if let chLvl = item.chapterSplits[localIdx] {
                        let splitPage = blk.sourcePage
                        let beforeFns = remainingChunkFns.filter { ($0.sourcePage ?? 0) < splitPage }
                        let afterFns = remainingChunkFns.filter { ($0.sourcePage ?? 0) >= splitPage }
                        currentChapterRawFootnotes.append(contentsOf: beforeFns)
                        remainingChunkFns = afterFns
                        flushChapter()
                        currentTitle = blk.text
                        currentLevel = chLvl
                    } else {
                        currentBlocks.append(blk)
                    }
                }
                currentChapterRawFootnotes.append(contentsOf: remainingChunkFns)
            }
        }
        flushChapter()

        if chapters.isEmpty {
            chapters = [BookChapter(title: project.title, level: 1, blocks: [], footnotes: [])]
        } else if chapters.count == 1 && chapters[0].title == "前言 / 卷首" {
            chapters[0].title = project.title
        }

        // Targeted ultra-low-token AI semantic anchor placement ONLY when "识别脚注" is enabled AND unanchored footnotes exist
        var finalUsage = totalUsage
        if config.enableFootnoteExtraction && useTextPolishStage && !Task.isCancelled {
            var totalRescued = 0
            for cIdx in chapters.indices {
                if Task.isCancelled { break }
                let missingCount = FootnoteEngine.unanchoredFootnoteIDs(in: chapters[cIdx]).count
                if missingCount > 0 {
                    onEvent(.info("正在为「\(chapters[cIdx].title)」中 \(missingCount) 条漏锚脚注进行省 Token 精准定位…"))
                    let rescued = await FootnoteEngine.locateMissingAnchorsWithAI(in: chapters[cIdx], config: config)
                    chapters[cIdx] = rescued.chapter
                    totalRescued += rescued.anchoredCount
                    finalUsage.promptTokens += rescued.usage.promptTokens
                    finalUsage.cacheHitTokens += rescued.usage.cacheHitTokens
                    finalUsage.completionTokens += rescued.usage.completionTokens
                }
            }
            if totalRescued > 0 {
                onEvent(.info("已完成 \(totalRescued) 条漏锚脚注的精准定位，并按章从 1 重新排号。"))
            }
        } else if !config.enableFootnoteExtraction {
            onEvent(.info("「识别脚注」已关闭：已跳过脚注排版与 AI 复核，并自动清理正文注码与页底注释。"))
        }

        let post = TextFidelityEngine.postProcessChapters(chapters, existingIssues: allFidelityIssues)
        project.chapters = post.chapters
        project.qualityIssues = post.issues
        project.textPageCount = totalTextPages
        project.ocrPageCount = totalOCRPages
        let langSample = post.chapters.flatMap(\.blocks).prefix(30).map(\.text).joined(separator: " ")
        project.language = PDFExtractionEngine.detectLanguage(langSample)

        // Copyright-page-only metadata extraction
        let pageSamples = post.chapters.flatMap(\.blocks).map { (pageNum: $0.sourcePage, text: $0.text) }
        let copyrightMeta = TextFidelityEngine.extractMetadataFromCopyrightPages(pageTexts: pageSamples)
        if let pub = copyrightMeta.publisher, !pub.isEmpty { project.publisher = pub }
        if let isbn = copyrightMeta.isbn, !isbn.isEmpty { project.isbn = isbn }
        if project.author == "佚名", let auth = copyrightMeta.author, !auth.isEmpty { project.author = auth }

        if isComplete {
            DualModelCheckpointStore.clear(for: pdfURL)
        } else {
            DualModelCheckpointStore.save(finalCP)
        }

        return DirectImportRunResult(
            project: project,
            completedBatches: finalCP.completedCount,
            totalBatches: totalChunks,
            totalUsage: finalUsage,
            isComplete: isComplete,
            interruptionError: runError,
            hasSavedDualCheckpoint: !isComplete && finalCP.completedCount > 0
        )
    }

    // MARK: - Stage 2A: Coalesced 25-Page Mega-Batch Minimal-Structure Consumer (Slashes Token Cost to ~¥0.15-¥0.35 / Book!)

    private static func runTextPolishStageForChunkGroup(
        chunks: [OCRProducedChunk],
        totalChunks: Int,
        isWarmup: Bool,
        textConfig: GeminiAPIConfig,
        coordinator: DualPipelineCoordinator,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async {
        guard !chunks.isEmpty else { return }

        // Flatten all non-anchor text blocks across the ~25-page mega-batch while remembering (chunkPos, localIdx)
        struct BlockLoc {
            let chunkPos: Int
            let localIdx: Int
        }
        var combinedTextBlocks: [ContentBlock] = []
        var locMap: [BlockLoc] = []

        for (cPos, ch) in chunks.enumerated() {
            for (bIdx, blk) in ch.blocks.enumerated() {
                if blk.kind != .image && blk.kind != .table && blk.kind != .divider {
                    combinedTextBlocks.append(blk)
                    locMap.append(BlockLoc(chunkPos: cPos, localIdx: bIdx))
                }
            }
        }

        let firstChunk = chunks.first!
        let lastChunk = chunks.last!
        let pageRange = "P.\(firstChunk.pageStart)–P.\(lastChunk.pageEnd)"
        let totalTextChars = combinedTextBlocks.reduce(0) { $0 + $1.text.count }

        let built = buildMinimalStructurePrompt(for: combinedTextBlocks)

        // Zero candidates across all ~25 pages -> 0 AI tokens!
        if built.candidateCount == 0 || combinedTextBlocks.isEmpty {
            for ch in chunks {
                let out = DualChunkOutput(
                    chunkIndex: ch.chunkIndex,
                    blocks: ch.blocks,
                    chapterSplits: [:],
                    footnotes: [:],
                    rawFootnotes: ch.footnotes,
                    fidelityIssues: [],
                    textPages: ch.textPages,
                    ocrPages: ch.ocrPages
                )
                await coordinator.recordCompletedChunk(out, addUsage: ch.ocrUsage)
                let chars = ch.blocks.reduce(0) { $0 + $1.text.count }
                onEvent(.batchSucceeded(
                    batchIndex: ch.chunkIndex,
                    totalBatches: totalChunks,
                    durationSec: 0.05,
                    addedChars: chars,
                    newChapters: 0,
                    removedClutter: 0,
                    kaitiAdded: 0,
                    footnotesAdded: ch.footnotes.count,
                    fixesApplied: 0,
                    mergesApplied: 0,
                    chapterTitles: [],
                    usage: ch.ocrUsage
                ))
            }
            return
        }

        onEvent(.batchSending(
            batchIndex: firstChunk.chunkIndex,
            totalBatches: totalChunks,
            pageRange: "\(pageRange)（合并 \(chunks.count) 段）",
            charCount: totalTextChars,
            isWarmup: isWarmup
        ))
        let start = Date()
        let sysPrompt = resolvedSystemPrompt(base: minimalStructureSystemPrompt, provider: textConfig.provider)

        // Single DeepSeek call for all ~25 pages with infinite in-window transient retry
        var diff = BatchDiffResult()
        var callUsage = AITokenUsage()
        var attempt = 0
        while true {
            if Task.isCancelled {
                await coordinator.recordError(AIError.cancelled)
                return
            }
            attempt += 1
            do {
                let (rawJSON, u) = try await callLLM(
                    config: textConfig,
                    systemPrompt: sysPrompt,
                    userPrompt: built.prompt,
                    expectJSON: true,
                    timeoutSeconds: 300
                )
                diff = try parseDiffJSON(rawJSON)
                callUsage = u
                break
            } catch AIError.cancelled {
                await coordinator.recordError(AIError.cancelled)
                return
            } catch {
                let isFatal: Bool = {
                    switch error {
                    case AIError.missingAPIKey, AIError.invalidURL:
                        return true
                    case AIError.httpError(let s, _):
                        return s == 401 || s == 402
                    default:
                        return false
                    }
                }()
                if isFatal {
                    await coordinator.recordError(error)
                    return
                }
                let backoff = min(30, attempt * 5)
                onEvent(.batchRetrying(batchIndex: firstChunk.chunkIndex, attempt: attempt, reason: "[合并精排 \(pageRange)] 自动重试（第 \(attempt) 次，\(backoff)s 后继续）：\(error.localizedDescription)"))
                if !(await PaddleOCRService.cancellableSleep(seconds: backoff)) {
                    await coordinator.recordError(AIError.cancelled)
                    return
                }
            }
        }

        // Apply integer-ID diff back onto mutable per-chunk block arrays
        var workingPerChunk: [[ContentBlock]] = chunks.map(\.blocks)
        var deletedPerChunk: [Set<Int>] = Array(repeating: [], count: chunks.count)
        var chapterMarkPerChunk: [[Int: Int]] = Array(repeating: [:], count: chunks.count)
        var newChaptersCount = 0
        var kaitiAddedCount = 0
        var mergesCount = 0
        var deletedCount = 0
        var chapterTitles: [String] = []

        for delId in diff.delete {
            let gIdx = delId - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            deletedPerChunk[loc.chunkPos].insert(loc.localIdx)
            deletedCount += 1
        }

        for h in diff.headings {
            let gIdx = h.id - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            workingPerChunk[loc.chunkPos][loc.localIdx].kind = (h.level <= 2) ? .heading2 : .heading3
            workingPerChunk[loc.chunkPos][loc.localIdx].text = TextFidelityEngine.cleanHeading(workingPerChunk[loc.chunkPos][loc.localIdx].text).cleaned
        }

        for q in diff.quotes {
            let gIdx = q - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            let blk = workingPerChunk[loc.chunkPos][loc.localIdx]
            if TextFidelityEngine.shouldAllowKaitiStyle(block: blk, aiKind: .kaitiQuote, isFirstParagraphOfChapter: false) {
                workingPerChunk[loc.chunkPos][loc.localIdx].kind = .kaitiQuote
                workingPerChunk[loc.chunkPos][loc.localIdx].autoTagNote = "\(textConfig.provider.shortName) 标楷引"
                kaitiAddedCount += 1
            }
        }

        for l in diff.letters {
            let gIdx = l - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            let blk = workingPerChunk[loc.chunkPos][loc.localIdx]
            if TextFidelityEngine.shouldAllowKaitiStyle(block: blk, aiKind: .kaitiLetter, isFirstParagraphOfChapter: false) {
                workingPerChunk[loc.chunkPos][loc.localIdx].kind = .kaitiLetter
                workingPerChunk[loc.chunkPos][loc.localIdx].autoTagNote = "\(textConfig.provider.shortName) 标楷信"
                kaitiAddedCount += 1
            }
        }

        for c in diff.captions {
            let gIdx = c - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            workingPerChunk[loc.chunkPos][loc.localIdx].kind = .caption
        }

        // Clear stale "疑似楷/仿宋" on paragraphs that DeepSeek did NOT confirm as quote/letter
        for cPos in workingPerChunk.indices {
            for bIdx in workingPerChunk[cPos].indices {
                if workingPerChunk[cPos][bIdx].kind == .paragraph && workingPerChunk[cPos][bIdx].autoTagNote == "疑似楷/仿宋" {
                    workingPerChunk[cPos][bIdx].autoTagNote = nil
                    workingPerChunk[cPos][bIdx].hasLayoutQuoteSignal = false
                }
            }
        }

        for chMark in diff.chapters {
            let gIdx = chMark.id - 1
            guard gIdx >= 0 && gIdx < locMap.count else { continue }
            let loc = locMap[gIdx]
            let lvl = max(1, min(3, chMark.level))
            chapterMarkPerChunk[loc.chunkPos][loc.localIdx] = lvl
            workingPerChunk[loc.chunkPos][loc.localIdx].kind = .heading1
            let cleanedTitle: String
            if let custom = chMark.title?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                cleanedTitle = TextFidelityEngine.cleanHeading(custom).cleaned
            } else {
                cleanedTitle = TextFidelityEngine.cleanHeading(workingPerChunk[loc.chunkPos][loc.localIdx].text).cleaned
            }
            workingPerChunk[loc.chunkPos][loc.localIdx].text = cleanedTitle
            chapterTitles.append(cleanedTitle)
            newChaptersCount += 1
        }

        for group in diff.merges where group.count >= 2 {
            let validGlobal = group.map { $0 - 1 }.filter { gIdx in
                guard gIdx >= 0 && gIdx < locMap.count else { return false }
                let loc = locMap[gIdx]
                return !deletedPerChunk[loc.chunkPos].contains(loc.localIdx)
            }
            guard let firstG = validGlobal.first, validGlobal.count >= 2 else { continue }
            let firstLoc = locMap[firstG]
            var combined = workingPerChunk[firstLoc.chunkPos][firstLoc.localIdx].text
            for followG in validGlobal.dropFirst() {
                let fLoc = locMap[followG]
                combined = PDFExtractionEngine.joinLineTexts(combined, workingPerChunk[fLoc.chunkPos][fLoc.localIdx].text)
                deletedPerChunk[fLoc.chunkPos].insert(fLoc.localIdx)
            }
            workingPerChunk[firstLoc.chunkPos][firstLoc.localIdx].text = combined
            mergesCount += 1
        }

        let elapsed = Date().timeIntervalSince(start)

        // Emit and persist each chunk cleanly so checkpoints remain per-chunk atomic!
        for (cPos, ch) in chunks.enumerated() {
            var outBlocks: [ContentBlock] = []
            var outSplits: [Int: Int] = [:]
            for (origIdx, blk) in workingPerChunk[cPos].enumerated() {
                if deletedPerChunk[cPos].contains(origIdx) { continue }
                let trimmed = blk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty && blk.kind != .image && blk.kind != .table && blk.kind != .divider { continue }
                if let chLvl = chapterMarkPerChunk[cPos][origIdx] {
                    outSplits[outBlocks.count] = chLvl
                }
                outBlocks.append(blk)
            }

            let isLastInGroup = (cPos == chunks.count - 1)
            let chunkUsage = isLastInGroup
                ? AITokenUsage(
                    promptTokens: ch.ocrUsage.promptTokens + callUsage.promptTokens,
                    cacheHitTokens: ch.ocrUsage.cacheHitTokens + callUsage.cacheHitTokens,
                    completionTokens: ch.ocrUsage.completionTokens + callUsage.completionTokens
                )
                : ch.ocrUsage

            let out = DualChunkOutput(
                chunkIndex: ch.chunkIndex,
                blocks: outBlocks,
                chapterSplits: outSplits,
                footnotes: [:],
                rawFootnotes: ch.footnotes,
                fidelityIssues: [],
                textPages: ch.textPages,
                ocrPages: ch.ocrPages
            )
            await coordinator.recordCompletedChunk(out, addUsage: chunkUsage)

            let chChars = ch.blocks.filter { $0.kind != .image && $0.kind != .table && $0.kind != .divider }.reduce(0) { $0 + $1.text.count }
            onEvent(.batchSucceeded(
                batchIndex: ch.chunkIndex,
                totalBatches: totalChunks,
                durationSec: isLastInGroup ? elapsed : 0.05,
                addedChars: chChars,
                newChapters: isLastInGroup ? newChaptersCount : 0,
                removedClutter: isLastInGroup ? deletedCount : 0,
                kaitiAdded: isLastInGroup ? kaitiAddedCount : 0,
                footnotesAdded: ch.footnotes.count,
                fixesApplied: 0,
                mergesApplied: isLastInGroup ? mergesCount : 0,
                chapterTitles: isLastInGroup ? chapterTitles : [],
                usage: chunkUsage
            ))
        }
    }

    // MARK: - Stage 2B: Real-Time Text Polish Consumer (Full-Text Mode + Infinite In-Window Retry)

    private static func runTextPolishStageForChunk(
        ocrChunk: OCRProducedChunk,
        contextBefore: String?,
        totalChunks: Int,
        isWarmup: Bool,
        textConfig: GeminiAPIConfig,
        coordinator: DualPipelineCoordinator,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async {
        let isMinimalMode = (textConfig.textPolishTokenMode == .minimalStructure)
        let maxCharsPerSubBatch = isMinimalMode ? 12000 : 3800
        let maxBlocksPerSubBatch = isMinimalMode ? 90 : 45

        enum LocalSeg {
            case anchor(ContentBlock)
            case textSubBatch([ContentBlock])
        }

        var localSegments: [LocalSeg] = []
        var curGroup: [ContentBlock] = []
        var curChars = 0
        func flushLocal() {
            if !curGroup.isEmpty {
                localSegments.append(.textSubBatch(curGroup))
                curGroup = []
                curChars = 0
            }
        }
        for blk in ocrChunk.blocks {
            if blk.kind == .image || blk.kind == .table || blk.kind == .divider {
                flushLocal()
                localSegments.append(.anchor(blk))
            } else {
                let len = blk.text.count
                if curChars > 0 && (curChars + len > maxCharsPerSubBatch || curGroup.count >= maxBlocksPerSubBatch) {
                    flushLocal()
                }
                curGroup.append(blk)
                curChars += len
            }
        }
        flushLocal()

        let totalTextChars = ocrChunk.blocks
            .filter { $0.kind != .image && $0.kind != .table && $0.kind != .divider }
            .reduce(0) { $0 + $1.text.count }

        if totalTextChars == 0 {
            let out = DualChunkOutput(
                chunkIndex: ocrChunk.chunkIndex,
                blocks: ocrChunk.blocks,
                chapterSplits: [:],
                footnotes: [:],
                rawFootnotes: ocrChunk.footnotes,
                fidelityIssues: [],
                textPages: ocrChunk.textPages,
                ocrPages: ocrChunk.ocrPages
            )
            await coordinator.recordCompletedChunk(out, addUsage: ocrChunk.ocrUsage)
            return
        }

        let pageRange = "P.\(ocrChunk.pageStart)–P.\(ocrChunk.pageEnd)"
        onEvent(.batchSending(batchIndex: ocrChunk.chunkIndex, totalBatches: totalChunks, pageRange: pageRange, charCount: totalTextChars, isWarmup: isWarmup))
        let start = Date()

        var assembledBlocks: [ContentBlock] = []
        var assembledSplits: [Int: Int] = [:]
        var assembledFootnotes: [String: String] = [:]
        var assembledIssues: [QualityIssue] = []
        var totalUsage = ocrChunk.ocrUsage
        var totalNewChapters = 0
        var totalDeleted = 0
        var totalKaiti = 0
        var totalFns = ocrChunk.footnotes.count
        var totalFixes = 0
        var totalMerges = 0
        var allChapterTitles: [String] = []
        var rollingContextBefore = contextBefore
        var subIdx = 0

        for seg in localSegments {
            switch seg {
            case .anchor(let anchorBlock):
                assembledBlocks.append(anchorBlock)

            case .textSubBatch(let subBlocks):
                subIdx += 1

                let sysPrompt: String
                let userPrompt: String
                if isMinimalMode {
                    let built = buildMinimalStructurePrompt(for: subBlocks)
                    if built.candidateCount == 0 {
                        // Pure narrative prose with no headings/quotes/footnotes -> 0 AI tokens!
                        assembledBlocks.append(contentsOf: subBlocks)
                        rollingContextBefore = subBlocks.last?.text
                        continue
                    }
                    sysPrompt = resolvedSystemPrompt(base: minimalStructureSystemPrompt, provider: textConfig.provider)
                    userPrompt = built.prompt
                } else {
                    sysPrompt = resolvedSystemPrompt(base: wholeBookDiffSystemPrompt, provider: textConfig.provider)
                    userPrompt = buildContextIsolatedUserPrompt(
                        blocks: subBlocks,
                        contextBefore: rollingContextBefore,
                        contextAfter: nil
                    )
                }

                // Infinite in-window retry on transient errors (byte-identical payload on every retry for cache hits!)
                var attempt = 0
                while true {
                    if Task.isCancelled {
                        await coordinator.recordError(AIError.cancelled)
                        return
                    }
                    attempt += 1
                    do {
                        let (rawJSON, u) = try await callLLM(
                            config: textConfig,
                            systemPrompt: sysPrompt,
                            userPrompt: userPrompt,
                            expectJSON: true,
                            timeoutSeconds: 300
                        )
                        let diff = try parseDiffJSON(rawJSON)
                        let applied = applyBatchDiff(
                            originalBlocks: subBlocks,
                            diff: diff,
                            batchIndex: ocrChunk.chunkIndex * 100 + subIdx,
                            mode: .wholeBook,
                            providerShortName: textConfig.provider.shortName
                        )

                        let baseOffset = assembledBlocks.count
                        for (localI, chLvl) in applied.chapterSplitIndices {
                            assembledSplits[baseOffset + localI] = chLvl
                        }
                        assembledBlocks.append(contentsOf: applied.blocks)
                        for (k, v) in applied.footnotes { assembledFootnotes[k] = v }
                        assembledIssues.append(contentsOf: applied.fidelityIssues)

                        totalUsage.promptTokens += u.promptTokens
                        totalUsage.cacheHitTokens += u.cacheHitTokens
                        totalUsage.completionTokens += u.completionTokens
                        totalNewChapters += diff.chapters.count
                        totalDeleted += diff.delete.count
                        totalKaiti += diff.quotes.count + diff.letters.count
                        totalFns += diff.footnotes.count
                        totalFixes += diff.fixes.count
                        totalMerges += diff.merges.count

                        let titles = diff.chapters.compactMap { m -> String? in
                            if let t = m.title, !t.isEmpty { return TextFidelityEngine.cleanHeading(t).cleaned }
                            let i = m.id - 1
                            return (i >= 0 && i < subBlocks.count) ? TextFidelityEngine.cleanHeading(subBlocks[i].text).cleaned : nil
                        }
                        allChapterTitles.append(contentsOf: titles)
                        rollingContextBefore = subBlocks.last?.text
                        break
                    } catch AIError.cancelled {
                        await coordinator.recordError(AIError.cancelled)
                        return
                    } catch {
                        let isFatal: Bool = {
                            switch error {
                            case AIError.missingAPIKey, AIError.invalidURL:
                                return true
                            case AIError.httpError(let s, _):
                                return s == 401 || s == 402
                            default:
                                return false
                            }
                        }()
                        if isFatal {
                            await coordinator.recordError(error)
                            return
                        }
                        let backoff = min(30, attempt * 5)
                        onEvent(.batchRetrying(batchIndex: ocrChunk.chunkIndex, attempt: attempt, reason: "[文本精排] 自动重试（第 \(attempt) 次，\(backoff)s 后继续，不退出）：\(error.localizedDescription)"))
                        if !(await PaddleOCRService.cancellableSleep(seconds: backoff)) {
                            await coordinator.recordError(AIError.cancelled)
                            return
                        }
                    }
                }
            }
        }

        let out = DualChunkOutput(
            chunkIndex: ocrChunk.chunkIndex,
            blocks: assembledBlocks,
            chapterSplits: assembledSplits,
            footnotes: assembledFootnotes,
            rawFootnotes: ocrChunk.footnotes,
            fidelityIssues: assembledIssues,
            textPages: ocrChunk.textPages,
            ocrPages: ocrChunk.ocrPages
        )
        await coordinator.recordCompletedChunk(out, addUsage: totalUsage)

        onEvent(.batchSucceeded(
            batchIndex: ocrChunk.chunkIndex,
            totalBatches: totalChunks,
            durationSec: Date().timeIntervalSince(start),
            addedChars: totalTextChars,
            newChapters: totalNewChapters,
            removedClutter: totalDeleted,
            kaitiAdded: totalKaiti,
            footnotesAdded: totalFns,
            fixesApplied: totalFixes,
            mergesApplied: totalMerges,
            chapterTitles: allChapterTitles,
            usage: totalUsage
        ))
    }

    // MARK: - Secondary Producer: Vision LLM OCR (4-Page Chunk)

    private static func runVisionOCRForChunk(
        document: PDFDocument,
        chunkIndex: Int,
        startIdx: Int,
        endIdx: Int,
        settings: TypesettingSettings,
        visionConfig: GeminiAPIConfig,
        visionConcurrency: Int,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async throws -> OCRProducedChunk {
        let payloads = (startIdx..<endIdx).map { PDFExtractionEngine.prepareVisionPage(document: document, idx: $0, settings: settings) }

        var resultsByPage: [Int: (blocks: [ContentBlock], footnotes: [FootnoteItem], usage: AITokenUsage)] = [:]
        var textPages = 0
        var ocrPages = 0

        try await withThrowingTaskGroup(of: (Int, [ContentBlock], [FootnoteItem], AITokenUsage, Bool).self) { group in
            var nextIdx = 0
            let initial = min(visionConcurrency, payloads.count)

            func addPageTask(_ payload: PDFExtractionEngine.VisionPagePayload) {
                group.addTask {
                    if payload.hasTextLayer {
                        return (payload.pageNum, payload.textBlocks, payload.footnotes, AITokenUsage(), true)
                    }
                    guard let jpeg = payload.pageJPEG else {
                        return (payload.pageNum, [], [], AITokenUsage(), false)
                    }
                    let (blocks, fns, usage) = try await ocrSingleScannedPageWithVision(
                        payload: payload,
                        jpeg: jpeg,
                        visionConfig: visionConfig,
                        onEvent: onEvent
                    )
                    return (payload.pageNum, blocks, fns, usage, false)
                }
            }

            for _ in 0..<initial {
                addPageTask(payloads[nextIdx])
                nextIdx += 1
            }

            while let (pNum, blks, fns, usage, isText) = try await group.next() {
                resultsByPage[pNum] = (blks, fns, usage)
                if isText { textPages += 1 } else { ocrPages += 1 }
                if nextIdx < payloads.count {
                    addPageTask(payloads[nextIdx])
                    nextIdx += 1
                }
            }
        }

        var mergedBlocks: [ContentBlock] = []
        var mergedFootnotes: [FootnoteItem] = []
        var totalUsage = AITokenUsage()
        for p in (startIdx + 1)...endIdx {
            if let item = resultsByPage[p] {
                mergedBlocks.append(contentsOf: item.blocks)
                mergedFootnotes.append(contentsOf: item.footnotes)
                totalUsage.promptTokens += item.usage.promptTokens
                totalUsage.cacheHitTokens += item.usage.cacheHitTokens
                totalUsage.completionTokens += item.usage.completionTokens
            }
        }

        return OCRProducedChunk(
            chunkIndex: chunkIndex,
            pageStart: startIdx + 1,
            pageEnd: endIdx,
            blocks: mergedBlocks,
            footnotes: mergedFootnotes,
            textPages: textPages,
            ocrPages: ocrPages,
            ocrUsage: totalUsage
        )
    }

    private static func ocrSingleScannedPageWithVision(
        payload: PDFExtractionEngine.VisionPagePayload,
        jpeg: Data,
        visionConfig: GeminiAPIConfig,
        onEvent: @escaping (AITelemetryEvent) -> Void
    ) async throws -> ([ContentBlock], [FootnoteItem], AITokenUsage) {
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            if Task.isCancelled { throw AIError.cancelled }
            do {
                let isDedicatedOCR = visionConfig.modelName.lowercased().contains("ocr")
                let (rawOut, usage) = try await callVisionLLM(
                    config: visionConfig,
                    systemPrompt: isDedicatedOCR ? "请忠实逐字识别图片中的全部文字与页底注释，跳过页眉页脚和独立页码，严禁删改虚词。" : visionOCRSystemPrompt,
                    userPrompt: isDedicatedOCR ? "请识别第 \(payload.pageNum) 页图片中的文字。" : "请忠实识别第 \(payload.pageNum) 页图片并按 JSON 格式输出。",
                    jpegData: jpeg,
                    expectJSON: !isDedicatedOCR,
                    timeoutSeconds: 240
                )
                var blocks: [ContentBlock] = []
                var footnotes: [FootnoteItem] = []

                if let parsed = try? parseVisionPageJSON(rawOut) {
                    if parsed.isPureIllustration == true && payload.pageNum > 1 {
                        blocks.append(ContentBlock(
                            kind: .image, text: "", imageData: jpeg,
                            imageCaption: nil,
                            sourcePage: payload.pageNum, isFromOCR: true, autoTagNote: "视觉识别插图"
                        ))
                    } else {
                        for fig in payload.figures {
                            blocks.append(ContentBlock(
                                kind: .image, text: "", imageData: fig,
                                imageCaption: nil,
                                sourcePage: payload.pageNum, isFromOCR: true, autoTagNote: "自动插入插图"
                            ))
                        }
                    }
                    for fn in (parsed.footnotes ?? []) {
                        let m = (fn.marker ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let t = (fn.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !m.isEmpty && !t.isEmpty { footnotes.append(FootnoteItem(marker: m, text: t)) }
                    }
                    for item in (parsed.blocks ?? []) {
                        let txt = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !txt.isEmpty else { continue }
                        let kindStr = (item.kind ?? "paragraph").lowercased()
                        let lvl = max(1, min(3, item.level ?? 1))
                        switch kindStr {
                        case "chapter": blocks.append(ContentBlock(kind: .heading1, text: txt, sourcePage: payload.pageNum, isFromOCR: true))
                        case "heading": blocks.append(ContentBlock(kind: lvl <= 2 ? .heading2 : .heading3, text: txt, sourcePage: payload.pageNum, isFromOCR: true))
                        case "quote": blocks.append(ContentBlock(kind: .kaitiQuote, text: txt, sourcePage: payload.pageNum, isFromOCR: true, hasLayoutQuoteSignal: true))
                        case "letter": blocks.append(ContentBlock(kind: .kaitiLetter, text: txt, sourcePage: payload.pageNum, isFromOCR: true, hasLayoutQuoteSignal: true))
                        case "caption": blocks.append(ContentBlock(kind: .caption, text: txt, sourcePage: payload.pageNum, isFromOCR: true))
                        default: blocks.append(ContentBlock(kind: .paragraph, text: txt, sourcePage: payload.pageNum, isFromOCR: true))
                        }
                    }
                    return (blocks, footnotes, usage)
                }

                for fig in payload.figures {
                    blocks.append(ContentBlock(
                        kind: .image, text: "", imageData: fig,
                        imageCaption: nil,
                        sourcePage: payload.pageNum, isFromOCR: true, autoTagNote: "自动插入插图"
                    ))
                }
                for rawLine in rawOut.components(separatedBy: .newlines) {
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty else { continue }
                    if line.hasPrefix("# ") {
                        blocks.append(ContentBlock(kind: .heading1, text: String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces), sourcePage: payload.pageNum, isFromOCR: true))
                    } else if line.hasPrefix("## ") {
                        blocks.append(ContentBlock(kind: .heading2, text: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), sourcePage: payload.pageNum, isFromOCR: true))
                    } else if line.hasPrefix("### ") {
                        blocks.append(ContentBlock(kind: .heading3, text: String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces), sourcePage: payload.pageNum, isFromOCR: true))
                    } else if let fn = PDFExtractionEngine.matchFootnoteStart(line) {
                        footnotes.append(FootnoteItem(marker: fn.marker, text: fn.rest))
                    } else {
                        blocks.append(ContentBlock(kind: .paragraph, text: PDFExtractionEngine.tokenizeInlineFootnotes(line), sourcePage: payload.pageNum, isFromOCR: true))
                    }
                }
                return (blocks, footnotes, usage)
            } catch AIError.cancelled {
                throw AIError.cancelled
            } catch {
                if attempt < maxAttempts {
                    let backoff = UInt64(attempt * 3)
                    onEvent(.batchRetrying(batchIndex: payload.pageNum, attempt: attempt, reason: "[视觉 OCR P.\(payload.pageNum)] \(error.localizedDescription)（\(backoff)s 后重试）"))
                    try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                    continue
                }
                throw error
            }
        }
        return ([], [], AITokenUsage())
    }

    private static func extractChapterSplitsFromOCRBlocks(_ blocks: [ContentBlock]) -> [Int: Int] {
        var splits: [Int: Int] = [:]
        for (i, b) in blocks.enumerated() where b.kind == .heading1 {
            splits[i] = 1
        }
        return splits
    }

    // MARK: - Multimodal Vision LLM Caller

    static func callVisionLLM(
        config: GeminiAPIConfig,
        systemPrompt: String,
        userPrompt: String,
        jpegData: Data,
        expectJSON: Bool = true,
        timeoutSeconds: TimeInterval
    ) async throws -> (String, AITokenUsage) {
        let base64 = jpegData.base64EncodedString()
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmedBase.isEmpty ? config.provider.defaultBaseURL : trimmedBase

        if config.provider == .gemini {
            let urlString = "\(base)/models/\(model):generateContent?key=\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)"
            guard let url = URL(string: urlString) else { throw AIError.invalidURL }
            var genCfg: [String: Any] = ["temperature": 0.1]
            if expectJSON { genCfg["responseMimeType"] = "application/json" }
            let body: [String: Any] = [
                "systemInstruction": ["role": "user", "parts": [["text": systemPrompt]]],
                "contents": [[
                    "role": "user",
                    "parts": [
                        ["text": userPrompt],
                        ["inlineData": ["mimeType": "image/jpeg", "data": base64]]
                    ]
                ]],
                "generationConfig": genCfg
            ]
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = timeoutSeconds
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw AIError.httpError(http.statusCode, String((String(data: data, encoding: .utf8) ?? "").prefix(220)))
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cands = json["candidates"] as? [[String: Any]],
                  let content = cands.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                throw AIError.emptyResponse
            }
            let text = parts.compactMap { $0["text"] as? String }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.emptyResponse }
            let meta = json["usageMetadata"] as? [String: Any]
            let usage = AITokenUsage(
                promptTokens: meta?["promptTokenCount"] as? Int ?? 0,
                cacheHitTokens: meta?["cachedContentTokenCount"] as? Int ?? 0,
                completionTokens: meta?["candidatesTokenCount"] as? Int ?? 0
            )
            return (text, usage)
        } else {
            let endpoint = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
            guard let url = URL(string: endpoint) else { throw AIError.invalidURL }
            var body: [String: Any] = [
                "model": model,
                "temperature": 0.1,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": [
                        ["type": "text", "text": userPrompt],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64)"]]
                    ]]
                ]
            ]
            if expectJSON { body["response_format"] = ["type": "json_object"] }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = timeoutSeconds
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performNetworkRequest(req, bypassSystemProxy: config.bypassSystemProxy)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw AIError.httpError(http.statusCode, String((String(data: data, encoding: .utf8) ?? "").prefix(220)))
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let text = msg["content"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIError.emptyResponse
            }
            let u = json["usage"] as? [String: Any]
            let usage = AITokenUsage(
                promptTokens: u?["prompt_tokens"] as? Int ?? 0,
                cacheHitTokens: u?["prompt_cache_hit_tokens"] as? Int ?? 0,
                completionTokens: u?["completion_tokens"] as? Int ?? 0
            )
            return (text, usage)
        }
    }

    private static func parseVisionPageJSON(_ raw: String) throws -> VisionPageJSON {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let nl = cleaned.firstIndex(of: "\n") { cleaned = String(cleaned[cleaned.index(after: nl)...]) }
            if cleaned.hasSuffix("```") { cleaned = String(cleaned.dropLast(3)) }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { throw AIError.invalidJSON(raw) }
        do {
            return try JSONDecoder().decode(VisionPageJSON.self, from: data)
        } catch {
            throw AIError.invalidJSON(cleaned)
        }
    }
}
