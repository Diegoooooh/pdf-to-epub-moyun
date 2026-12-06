import Foundation
import PDFKit
import CoreGraphics
import AppKit

/// 百度 AI Studio PaddleOCR 异步作业客户端（严格对齐官方 /api/v2/ocr/jobs 协议）
/// - 线程安全的 CoreGraphics CGPDFDocument 切分子 PDF（整本 ≤ 每段页数且 ≤ 42MB 时直接上传原文件）
/// - 默认直连国内百度接口（绕过系统代理，避免代理 500/502）
/// - 除令牌无效(401) / 今日额度用尽(12001) / 手动暂停外，遇错在进度窗口内无限自动退避重试，绝不意外退出
enum PaddleOCRService {

    static let defaultJobURL = "https://paddleocr.aistudio-app.com/api/v2/ocr/jobs"

    static let presetModels: [(id: String, label: String)] = [
        ("PaddleOCR-VL-1.6", "PaddleOCR-VL-1.6（推荐）"),
        ("PP-StructureV3", "PP-StructureV3（版面/目录稳）"),
        ("PP-OCRv6", "PP-OCRv6（纯文字极速）")
    ]

    struct ChunkOCRResult: Sendable {
        let blocks: [ContentBlock]
        let footnotes: [FootnoteItem]
        let imageCount: Int
        let parsedPages: Int
    }

    enum PaddleError: LocalizedError {
        case missingToken
        case invalidURL
        case sliceFailed(String)
        case httpError(Int, String)
        case apiError(Int, String)
        case jobFailed(String)
        case stalledJob(String)
        case pollTimeout
        case cancelled

        var errorDescription: String? {
            switch self {
            case .missingToken:
                return "尚未配置百度 AI Studio 访问令牌，请在「API 设置 → OCR 接口」中填写。"
            case .invalidURL:
                return "PaddleOCR 接口地址格式无效，请检查 Job URL。"
            case .sliceFailed(let msg):
                return "切分子 PDF 失败：\(msg)"
            case .httpError(let code, let detail):
                if code == 401 || code == 403 {
                    return "百度 AI Studio 访问令牌无效或已达当日配额（HTTP \(code)）：\(detail)"
                }
                if code == 429 {
                    return "百度 PaddleOCR 请求频率过高或已达今日解析上限（HTTP 429）：\(detail)"
                }
                if code == 500 {
                    return "PaddleOCR 服务器返回 HTTP 500（\(detail)）"
                }
                return "PaddleOCR 接口返回 HTTP \(code)：\(detail)"
            case .apiError(let code, let msg):
                switch code {
                case 401: return "百度 AI Studio 令牌无效（错误码 401）：\(msg)"
                case 10003: return "子 PDF 体积超出 50 MB 限制（错误码 10003），请在设置中调小「每段切分页数」。"
                case 10006: return "子 PDF 页数超出限制（错误码 10006），请将「每段切分页数」调至 100 页以内。"
                case 10007: return "PaddleOCR 模型名无效（错误码 10007）：\(msg)"
                case 10010: return "PaddleOCR 任务队列已满（错误码 10010）"
                case 12001: return "已达该模型今日免费解析页数上限（错误码 12001），可切换其他模型（如 PP-StructureV3）继续。"
                case 12002: return "PaddleOCR 请求频率过高（错误码 12002）"
                default: return "PaddleOCR 返回错误（\(code)）：\(msg)"
                }
            case .jobFailed(let reason):
                return "PaddleOCR 作业解析失败：\(reason)"
            case .stalledJob(let detail):
                return "云端作业停滞（\(detail)）"
            case .pollTimeout:
                return "单段轮询超时"
            case .cancelled:
                return "已暂停 PaddleOCR 解析，已完成批次均已保存。"
            }
        }

        /// 仅鉴权失败、模型名无效、今日额度耗尽或手动取消才终止任务；其余一切错误全部在进度窗口内自动无限重试！
        var isFatalError: Bool {
            switch self {
            case .missingToken, .invalidURL, .cancelled:
                return true
            case .httpError(let code, _):
                return code == 401 || code == 403
            case .apiError(let code, _):
                return code == 401 || code == 10007 || code == 12001
            default:
                return false
            }
        }
    }

    static func cancellableSleep(seconds: Int) async -> Bool {
        for _ in 0..<max(1, seconds) {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return !Task.isCancelled
    }

    // MARK: - Live Multi-Source PaddleOCR Model Discovery

    private static func makeURL(host: String, path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = path
        return comps.url
    }

    /// 智能多源拉取百度 PaddleOCR 最新模型列表：
    /// 1) 实时解析百度 AI Studio 官方文档页中的最新模型 ID（自动发现后续迭代版本）
    /// 2) 同步 GitHub 仓库远程清单 paddle-models.json（免重新编译即可更新）
    /// 3) 合并内置最新预设作为兜底，并按系列与版本号降序排列
    static func fetchAvailableModels(config: GeminiAPIConfig) async -> (models: [String], sourceSummary: String) {
        var collected = Set<String>()
        var hitSources: [String] = []

        // 1. Live fetch from Baidu AI Studio official PaddleOCR docs
        let docPaths = ["/ai-doc/AISTUDIO/fml7mozw5", "/ai-doc/AISTUDIO/Mml7n69e7"]
        var baiduModels = Set<String>()
        for path in docPaths {
            guard let url = makeURL(host: "ai.baidu.com", path: path) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 10
            if let (data, resp) = try? await performPaddleRequest(req, bypassSystemProxy: config.paddleBypassSystemProxy),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let html = String(data: data, encoding: .utf8) {
                for m in extractModelIDsFromText(html) {
                    baiduModels.insert(m)
                }
            }
            if !baiduModels.isEmpty { break }
        }
        if !baiduModels.isEmpty {
            collected.formUnion(baiduModels)
            hitSources.append("百度官方文档")
        }

        // 2. Sync remote manifest from GitHub repository via official GitHub Contents API
        if let manifestURL = makeURL(host: "api.github.com", path: "/repos/Diegoooooh/pdf-to-epub-moyun/contents/paddle-models.json") {
            var req = URLRequest(url: manifestURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 10
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
            if let (data, resp) = try? await GeminiAIService.performNetworkRequest(req, bypassSystemProxy: false),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = json["models"] as? [String] {
                let valid = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !valid.isEmpty {
                    collected.formUnion(valid)
                    hitSources.append("GitHub 远程清单")
                }
            }
        }

        // 3. Merge built-in presets & currently selected model so list is never empty
        for preset in presetModels {
            collected.insert(preset.id)
        }
        let current = config.paddleModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty {
            collected.insert(current)
        }

        let sorted = sortPaddleModels(Array(collected))
        let summary = hitSources.isEmpty
            ? "已加载 \(sorted.count) 个内置模型（在线源暂不可达，仍可手动输入任意新模型名）"
            : "已拉取 \(sorted.count) 个模型（来源：\(hitSources.joined(separator: " + "))）"
        return (sorted, summary)
    }

    private static func extractModelIDsFromText(_ text: String) -> [String] {
        let pattern = #"(?<![A-Za-z0-9_-])((?:PaddleOCR-VL(?:-[0-9]+(?:\.[0-9]+)*)?)|(?:PP-StructureV[0-9]+(?:\.[0-9]+)*)|(?:PP-OCRv[0-9]+(?:\.[0-9]+)*))(?![A-Za-z0-9_-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [String] = []
        for m in matches {
            let token = ns.substring(with: m.range(at: 1))
            if !token.isEmpty { out.append(token) }
        }
        return out
    }

    private static func sortPaddleModels(_ models: [String]) -> [String] {
        func familyRank(_ name: String) -> Int {
            let lower = name.lowercased()
            if lower.hasPrefix("paddleocr-vl") { return 0 }
            if lower.hasPrefix("pp-structure") { return 1 }
            if lower.hasPrefix("pp-ocr") { return 2 }
            return 3
        }
        func versionTuple(_ name: String) -> [Int] {
            guard let rx = try? NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)*"#),
                  let m = rx.matches(in: name, range: NSRange(location: 0, length: (name as NSString).length)).last else {
                return [0]
            }
            let verStr = (name as NSString).substring(with: m.range)
            return verStr.split(separator: ".").compactMap { Int($0) }
        }
        return models.sorted { a, b in
            let fa = familyRank(a), fb = familyRank(b)
            if fa != fb { return fa < fb }
            let va = versionTuple(a), vb = versionTuple(b)
            for i in 0..<max(va.count, vb.count) {
                let da = i < va.count ? va[i] : 0
                let db = i < vb.count ? vb[i] : 0
                if da != db { return da > db }
            }
            return a.count > b.count
        }
    }

    // MARK: - Zero-Quota Connection & Token Test

    static func testConnection(config: GeminiAPIConfig) async throws -> String {
        let token = config.paddleToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw PaddleError.missingToken }
        let base = normalizedJobURL(config.paddleJobURL)
        guard let url = URL(string: "\(base)/ocrjob-000000000000") else { throw PaddleError.invalidURL }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")

        let start = Date()
        let (data, response) = try await performPaddleRequest(req, bypassSystemProxy: config.paddleBypassSystemProxy)
        let ms = Int(Date().timeIntervalSince(start) * 1000)

        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let apiCode = json["code"] as? Int ?? -1
        let apiMsg = json["msg"] as? String ?? String(data: data, encoding: .utf8) ?? ""

        if httpCode == 401 || apiCode == 401 {
            throw PaddleError.apiError(401, apiMsg.isEmpty ? "请检查 AI Studio 访问令牌是否正确" : apiMsg)
        }
        if httpCode == 403 || apiCode == 12001 {
            throw PaddleError.httpError(403, apiMsg)
        }
        if httpCode == 404 || apiCode == 11001 || (200...299).contains(httpCode) {
            return "连接成功（令牌有效 · 模型：\(config.paddleModel) · \(ms) ms · 0 页配额消耗）"
        }
        throw PaddleError.httpError(httpCode, String(apiMsg.prefix(200)))
    }

    // MARK: - Thread-Safe CoreGraphics Sub-PDF Slicing

    static func slicePDF(pdfURL: URL, startIdx: Int, endIdx: Int, totalPages: Int) -> Data? {
        guard startIdx >= 0, endIdx > startIdx, endIdx <= totalPages else { return nil }

        if startIdx == 0 && endIdx == totalPages,
           let attrs = try? FileManager.default.attributesOfItem(atPath: pdfURL.path),
           let fileSize = attrs[.size] as? Int,
           fileSize > 100 && fileSize <= 42 * 1024 * 1024,
           let rawData = try? Data(contentsOf: pdfURL) {
            return rawData
        }

        guard let cgDoc = CGPDFDocument(pdfURL as CFURL) else { return nil }
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else { return nil }

        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else { return nil }

        var writtenPages = 0
        for zeroBasedIdx in startIdx..<endIdx {
            let oneBased = zeroBasedIdx + 1
            guard let cgPage = cgDoc.page(at: oneBased) else { continue }
            var mediaBox = cgPage.getBoxRect(.mediaBox)
            if mediaBox.isEmpty || mediaBox.width < 10 || mediaBox.height < 10 {
                mediaBox = defaultBox
            }
            var pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)
            ]
            let cropBox = cgPage.getBoxRect(.cropBox)
            if !cropBox.isEmpty && cropBox.width >= 10 && cropBox.height >= 10 {
                var cb = cropBox
                pageInfo[kCGPDFContextCropBox] = Data(bytes: &cb, count: MemoryLayout<CGRect>.size)
            }
            ctx.beginPDFPage(pageInfo as CFDictionary)
            ctx.saveGState()
            ctx.drawPDFPage(cgPage)
            ctx.restoreGState()
            ctx.endPDFPage()
            writtenPages += 1
        }
        ctx.closePDF()

        guard writtenPages > 0 else { return nil }
        let result = mutableData as Data
        guard result.count > 100,
              let header = String(data: result.prefix(5), encoding: .ascii),
              header == "%PDF-" else {
            return nil
        }
        return result
    }

    // MARK: - Single-Page JPEG Renderer (Used when Baidu cloud PDF preprocessor fails with "系统错误-文件处理失败")

    static func renderPageToJPEG(pdfURL: URL, zeroBasedIndex: Int, dpi: CGFloat = 180) -> Data? {
        guard let cgDoc = CGPDFDocument(pdfURL as CFURL),
              let cgPage = cgDoc.page(at: zeroBasedIndex + 1) else { return nil }

        var box = cgPage.getBoxRect(.cropBox)
        if box.isEmpty || box.width < 10 || box.height < 10 {
            box = cgPage.getBoxRect(.mediaBox)
        }
        if box.isEmpty || box.width < 10 || box.height < 10 {
            box = CGRect(x: 0, y: 0, width: 595, height: 842)
        }

        let scale = dpi / 72.0
        let rotation = ((cgPage.rotationAngle % 360) + 360) % 360
        let pageW = (rotation == 90 || rotation == 270) ? box.height : box.width
        let pageH = (rotation == 90 || rotation == 270) ? box.width : box.height

        let pixelW = max(200, min(2600, Int((pageW * scale).rounded())))
        let pixelH = max(200, min(3600, Int((pageH * scale).rounded())))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let bmpCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        bmpCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        bmpCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        bmpCtx.interpolationQuality = .high

        let drawRect = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
        let transform = cgPage.getDrawingTransform(.cropBox, rect: drawRect, rotate: 0, preserveAspectRatio: true)
        bmpCtx.concatenate(transform)
        bmpCtx.drawPDFPage(cgPage)

        guard let cgImg = bmpCtx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }

    /// 当百度云端 PDF 预处理器返回「系统错误-文件处理失败」时，自动改用逐页 JPEG 图片直传模式（实测秒过！）
    private static func processSubPDFAsImages(
        pdfURL: URL,
        startIdx: Int,
        endIdx: Int,
        config: GeminiAPIConfig,
        onStatus: @escaping (String) -> Void
    ) async throws -> ChunkOCRResult {
        let pageIndices = Array(startIdx..<endIdx)
        let pageLabel = "P.\(startIdx + 1)–P.\(endIdx)"
        let maxConcurrent = min(3, max(1, pageIndices.count))

        var resultsByPage: [Int: ChunkOCRResult] = [:]
        var doneCount = 0

        try await withThrowingTaskGroup(of: (Int, ChunkOCRResult).self) { group in
            var nextPos = 0

            func enqueue(_ zIdx: Int) {
                group.addTask {
                    let pageNum = zIdx + 1
                    guard let jpegData = renderPageToJPEG(pdfURL: pdfURL, zeroBasedIndex: zIdx, dpi: 180) else {
                        return (pageNum, ChunkOCRResult(blocks: [], footnotes: [], imageCount: 0, parsedPages: 1))
                    }
                    let fname = "page_\(pageNum).jpg"
                    let singleLabel = "P.\(pageNum)"
                    var attempt = 0
                    while true {
                        if Task.isCancelled { throw PaddleError.cancelled }
                        attempt += 1
                        do {
                            let jobId = try await submitJob(
                                fileData: jpegData,
                                filename: fname,
                                mimeType: "image/jpeg",
                                config: config
                            )
                            let jsonlURL = try await pollJobUntilDone(
                                jobId: jobId,
                                pageLabel: singleLabel,
                                config: config,
                                onStatus: { _ in }
                            )
                            let parsed = try await downloadAndParseJSONL(
                                jsonlURLString: jsonlURL,
                                startPageNum: pageNum,
                                pdfURL: pdfURL,
                                config: config
                            )
                            return (pageNum, parsed)
                        } catch let err as PaddleError {
                            if err.isFatalError { throw err }
                            let waitSec = min(20, attempt * 3)
                            onStatus("[PaddleOCR \(singleLabel)] 图片识别重试（第 \(attempt) 次，\(waitSec)s 后）：\(err.localizedDescription)")
                            if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
                        } catch {
                            if Task.isCancelled { throw PaddleError.cancelled }
                            let waitSec = min(20, attempt * 3)
                            onStatus("[PaddleOCR \(singleLabel)] 网络重试（第 \(attempt) 次，\(waitSec)s 后）：\(error.localizedDescription)")
                            if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
                        }
                    }
                }
            }

            for _ in 0..<maxConcurrent {
                enqueue(pageIndices[nextPos])
                nextPos += 1
            }

            while let (pNum, res) = try await group.next() {
                resultsByPage[pNum] = res
                doneCount += 1
                if doneCount % 5 == 0 || doneCount == pageIndices.count {
                    onStatus("[PaddleOCR \(pageLabel)] 图片直传模式已完成 \(doneCount)/\(pageIndices.count) 页...")
                }
                if nextPos < pageIndices.count && !Task.isCancelled {
                    enqueue(pageIndices[nextPos])
                    nextPos += 1
                }
            }
        }

        var allBlocks: [ContentBlock] = []
        var allFootnotes: [FootnoteItem] = []
        var totalImgs = 0
        var totalParsed = 0
        for zIdx in pageIndices {
            let pNum = zIdx + 1
            if let r = resultsByPage[pNum] {
                allBlocks.append(contentsOf: r.blocks)
                allFootnotes.append(contentsOf: r.footnotes)
                totalImgs += r.imageCount
                totalParsed += max(1, r.parsedPages)
            }
        }
        return ChunkOCRResult(blocks: allBlocks, footnotes: allFootnotes, imageCount: totalImgs, parsedPages: totalParsed)
    }

    // MARK: - Full Async Job Execution with Automatic Image-Direct Fallback & Infinite In-Window Auto-Retry

    static func processSubPDF(
        pdfURL: URL,
        totalPages: Int,
        startIdx: Int,
        endIdx: Int,
        config: GeminiAPIConfig,
        onStatus: @escaping (String) -> Void
    ) async throws -> ChunkOCRResult {
        guard let pdfData = slicePDF(pdfURL: pdfURL, startIdx: startIdx, endIdx: endIdx, totalPages: totalPages) else {
            throw PaddleError.sliceFailed("无法切分第 \(startIdx + 1)–\(endIdx) 页")
        }

        let maxUploadBytes = 42 * 1024 * 1024
        if pdfData.count > maxUploadBytes && (endIdx - startIdx) > 1 {
            let mid = startIdx + (endIdx - startIdx) / 2
            let left = try await processSubPDF(pdfURL: pdfURL, totalPages: totalPages, startIdx: startIdx, endIdx: mid, config: config, onStatus: onStatus)
            let right = try await processSubPDF(pdfURL: pdfURL, totalPages: totalPages, startIdx: mid, endIdx: endIdx, config: config, onStatus: onStatus)
            return ChunkOCRResult(
                blocks: left.blocks + right.blocks,
                footnotes: left.footnotes + right.footnotes,
                imageCount: left.imageCount + right.imageCount,
                parsedPages: left.parsedPages + right.parsedPages
            )
        }

        let filename = "chunk_p\(startIdx + 1)_p\(endIdx).pdf"
        let pageLabel = "P.\(startIdx + 1)–P.\(endIdx)"

        var attempt = 0
        while true {
            if Task.isCancelled { throw PaddleError.cancelled }
            attempt += 1
            do {
                let retrySuffix = attempt > 1 ? "（第 \(attempt) 次自动重试）" : ""
                onStatus("[PaddleOCR \(pageLabel)] 上传子 PDF（\(ByteCountFormatter.string(fromByteCount: Int64(pdfData.count), countStyle: .file))）\(retrySuffix)...")
                let jobId = try await submitJob(fileData: pdfData, filename: filename, mimeType: "application/pdf", config: config)
                onStatus("[PaddleOCR \(pageLabel)] 作业已提交（\(jobId)），等待云端解析...")

                let jsonlURL = try await pollJobUntilDone(
                    jobId: jobId,
                    pageLabel: pageLabel,
                    config: config,
                    onStatus: onStatus
                )

                onStatus("[PaddleOCR \(pageLabel)] 正在下载解析结果与插图...")
                let result = try await downloadAndParseJSONL(
                    jsonlURLString: jsonlURL,
                    startPageNum: startIdx + 1,
                    pdfURL: pdfURL,
                    config: config
                )
                return result
            } catch let err as PaddleError {
                if err.isFatalError { throw err }

                // If Baidu's cloud PDF parser fails ("系统错误-文件处理失败"), immediately switch to direct JPEG image upload!
                if case .jobFailed(let reason) = err,
                   (reason.contains("文件处理失败") || reason.contains("文件")) {
                    onStatus("[PaddleOCR \(pageLabel)] 百度云端 PDF 解析异常（\(reason)），自动切换「逐页图片直传」模式（3 路并发）...")
                    return try await processSubPDFAsImages(
                        pdfURL: pdfURL,
                        startIdx: startIdx,
                        endIdx: endIdx,
                        config: config,
                        onStatus: onStatus
                    )
                }

                let waitSec = min(30, attempt * 5)
                onStatus("[PaddleOCR \(pageLabel)] 遇错自动重试（第 \(attempt) 次，\(waitSec)s 后继续，不退出）：\(err.localizedDescription)")
                if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
            } catch let aiErr as GeminiAIService.AIError {
                if case .cancelled = aiErr { throw PaddleError.cancelled }
                let waitSec = min(30, attempt * 5)
                onStatus("[PaddleOCR \(pageLabel)] 网络波动自动重试（第 \(attempt) 次，\(waitSec)s 后继续，不退出）：\(aiErr.localizedDescription)")
                if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
            } catch {
                if Task.isCancelled { throw PaddleError.cancelled }
                let waitSec = min(30, attempt * 5)
                onStatus("[PaddleOCR \(pageLabel)] 异常自动重试（第 \(attempt) 次，\(waitSec)s 后继续，不退出）：\(error.localizedDescription)")
                if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
            }
        }
    }

    // MARK: - Step 1: POST /api/v2/ocr/jobs

    private static func submitJob(fileData: Data, filename: String, mimeType: String, config: GeminiAPIConfig) async throws -> String {
        let token = config.paddleToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw PaddleError.missingToken }
        let base = normalizedJobURL(config.paddleJobURL)
        guard let url = URL(string: base) else { throw PaddleError.invalidURL }

        let model = config.paddleModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlainOCR = model.uppercased().hasPrefix("PP-OCR")
        let optionalJSON = isPlainOCR
            ? "{\"useDocOrientationClassify\": false, \"useDocUnwarping\": false, \"useTextlineOrientation\": false}"
            : "{\"useDocOrientationClassify\": false, \"useDocUnwarping\": false, \"useChartRecognition\": false}"

        let boundary = "----MoYunPaddleBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func appendField(name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField(name: "model", value: model)
        appendField(name: "optionalPayload", value: optionalJSON)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        req.httpBody = body

        let (data, response) = try await performPaddleRequest(req, bypassSystemProxy: config.paddleBypassSystemProxy)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let rawBody = String(data: data, encoding: .utf8) ?? ""
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]

        if let apiCode = json?["code"] as? Int, apiCode != 0 {
            let msg = json?["msg"] as? String ?? rawBody
            let trace = (json?["traceId"] as? String).map { " [traceId:\($0)]" } ?? ""
            throw PaddleError.apiError(apiCode, "\(msg)\(trace)")
        }
        if !(200...299).contains(httpCode) {
            throw PaddleError.httpError(httpCode, String(rawBody.prefix(280)))
        }
        guard let dataObj = json?["data"] as? [String: Any],
              let jobId = dataObj["jobId"] as? String,
              !jobId.isEmpty else {
            throw PaddleError.jobFailed("提交成功但未返回 jobId：\(rawBody.prefix(160))")
        }
        return jobId
    }

    // MARK: - Step 2: GET /api/v2/ocr/jobs/{jobId} (5s Interval + Deduped Logs + Infinite Transient Tolerance)

    private static func pollJobUntilDone(
        jobId: String,
        pageLabel: String,
        config: GeminiAPIConfig,
        onStatus: @escaping (String) -> Void
    ) async throws -> String {
        let token = config.paddleToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = normalizedJobURL(config.paddleJobURL)
        guard let url = URL(string: "\(base)/\(jobId)") else { throw PaddleError.invalidURL }

        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(1200)
        var lastProgressAt = startedAt
        var lastExtractedPages = -1
        var lastLoggedKey = ""
        var lastLogAt = Date.distantPast
        var transientCount = 0

        while Date() < deadline {
            if Task.isCancelled { throw PaddleError.cancelled }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 60
            req.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await performPaddleRequest(req, bypassSystemProxy: config.paddleBypassSystemProxy)
            } catch let aiErr as GeminiAIService.AIError {
                if case .cancelled = aiErr { throw PaddleError.cancelled }
                transientCount += 1
                let waitSec = min(20, 5 + transientCount * 2)
                if transientCount == 1 || transientCount % 3 == 0 {
                    onStatus("[PaddleOCR \(pageLabel)] 轮询网络波动（第 \(transientCount) 次），\(waitSec)s 后继续查询原任务...")
                }
                if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
                continue
            }

            let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawBody = String(data: data, encoding: .utf8) ?? ""
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]

            if [408, 429, 500, 502, 503, 504].contains(httpCode) || (json?["code"] as? Int) == 500 {
                transientCount += 1
                let waitSec = min(20, 5 + transientCount * 2)
                if transientCount == 1 || transientCount % 3 == 0 {
                    onStatus("[PaddleOCR \(pageLabel)] 轮询遇临时 HTTP \(httpCode)（第 \(transientCount) 次），\(waitSec)s 后继续查询...")
                }
                if !(await cancellableSleep(seconds: waitSec)) { throw PaddleError.cancelled }
                continue
            }
            transientCount = 0

            if let apiCode = json?["code"] as? Int, apiCode != 0 {
                let msg = json?["msg"] as? String ?? rawBody
                throw PaddleError.apiError(apiCode, msg)
            }
            if !(200...299).contains(httpCode) {
                throw PaddleError.httpError(httpCode, String(rawBody.prefix(240)))
            }

            let dataObj = json?["data"] as? [String: Any] ?? [:]
            let state = (dataObj["state"] as? String ?? "").lowercased()
            let now = Date()
            let elapsedSec = Int(now.timeIntervalSince(startedAt))

            switch state {
            case "pending":
                let key = "pending"
                if key != lastLoggedKey || now.timeIntervalSince(lastLogAt) >= 30 {
                    lastLoggedKey = key
                    lastLogAt = now
                    onStatus("[PaddleOCR \(pageLabel)] 云端排队中（已等待 \(elapsedSec)s）...")
                }
                if now.timeIntervalSince(lastProgressAt) >= 240 {
                    throw PaddleError.stalledJob("排队超过 4 分钟无响应")
                }

            case "running":
                let prog = dataObj["extractProgress"] as? [String: Any]
                let ext = parseFlexInt(prog?["extractedPages"])
                let tot = parseFlexInt(prog?["totalPages"])
                if ext > lastExtractedPages {
                    lastExtractedPages = ext
                    lastProgressAt = now
                }
                let key = "running_\(ext)_\(tot)"
                if key != lastLoggedKey || now.timeIntervalSince(lastLogAt) >= 30 {
                    lastLoggedKey = key
                    lastLogAt = now
                    if tot > 0 {
                        let waitNote = elapsedSec >= 25 ? "（已耗时 \(elapsedSec)s）" : ""
                        onStatus("[PaddleOCR \(pageLabel)] 云端解析中 \(ext)/\(tot) 页\(waitNote)...")
                    } else {
                        onStatus("[PaddleOCR \(pageLabel)] 云端解析中（已耗时 \(elapsedSec)s）...")
                    }
                }
                if now.timeIntervalSince(lastProgressAt) >= 240 {
                    throw PaddleError.stalledJob("停留在 \(ext)/\(max(1, tot)) 页超过 4 分钟")
                }

            case "done":
                if let resultUrl = dataObj["resultUrl"] as? [String: Any],
                   let jsonUrl = resultUrl["jsonUrl"] as? String, !jsonUrl.isEmpty {
                    return jsonUrl
                }
                throw PaddleError.jobFailed("作业完成但缺少 resultUrl.jsonUrl")

            case "failed":
                let errMsg = dataObj["errorMsg"] as? String ?? "云端解析失败"
                throw PaddleError.jobFailed(errMsg)

            default:
                break
            }

            if !(await cancellableSleep(seconds: 5)) { throw PaddleError.cancelled }
        }

        throw PaddleError.pollTimeout
    }

    // MARK: - Smart Proxy-Safe Network Wrapper

    private static func performPaddleRequest(_ req: URLRequest, bypassSystemProxy: Bool) async throws -> (Data, URLResponse) {
        let (data, response) = try await GeminiAIService.performNetworkRequest(req, bypassSystemProxy: bypassSystemProxy)
        if !bypassSystemProxy,
           let http = response as? HTTPURLResponse,
           [500, 502, 503, 504].contains(http.statusCode) {
            if let (directData, directResp) = try? await GeminiAIService.performNetworkRequest(req, bypassSystemProxy: true) {
                return (directData, directResp)
            }
        }
        return (data, response)
    }

    // MARK: - Step 3: Download JSONL + Download Cropped Figures + Build Ordered Blocks

    private static func downloadAndParseJSONL(
        jsonlURLString: String,
        startPageNum: Int,
        pdfURL: URL? = nil,
        config: GeminiAPIConfig
    ) async throws -> ChunkOCRResult {
        guard let url = URL(string: jsonlURLString) else { throw PaddleError.invalidURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        let (data, response) = try await performPaddleRequest(req, bypassSystemProxy: config.paddleBypassSystemProxy)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PaddleError.httpError(http.statusCode, "下载 JSONL 结果失败")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw PaddleError.jobFailed("JSONL 编码解析失败")
        }
        return await parseJSONLText(
            text,
            startPageNum: startPageNum,
            pdfURL: pdfURL,
            bypassSystemProxy: config.paddleBypassSystemProxy,
            enableFootnotes: config.enableFootnoteExtraction
        )
    }

    static func parseJSONLText(
        _ jsonlText: String,
        startPageNum: Int,
        pdfURL: URL? = nil,
        bypassSystemProxy: Bool,
        enableFootnotes: Bool = true
    ) async -> ChunkOCRResult {
        var allBlocks: [ContentBlock] = []
        var allFootnotes: [FootnoteItem] = []
        var imageCount = 0
        var pageOffset = 0

        let lines = jsonlText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // First pass: collect layoutBoxes across all pages in this chunk to build a multi-page Songti baseline
        var chunkPagesBoxes: [(pageNum: Int, boxes: [LocalFontClassifier.PageLayoutBox])] = []
        var previewOffset = 0
        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let resultObj = root["result"] as? [String: Any] else { continue }
            if let layoutResults = resultObj["layoutParsingResults"] as? [[String: Any]] {
                for res in layoutResults {
                    let p = startPageNum + previewOffset
                    previewOffset += 1
                    let pruned = res["prunedResult"] as? [String: Any] ?? [:]
                    let boxes = extractLayoutBoxes(from: pruned)
                    if !boxes.isEmpty { chunkPagesBoxes.append((p, boxes)) }
                }
            } else if let ocrResults = resultObj["ocrResults"] as? [[String: Any]] {
                for res in ocrResults {
                    let p = startPageNum + previewOffset
                    previewOffset += 1
                    let pruned = res["prunedResult"] as? [String: Any] ?? [:]
                    let texts = pruned["rec_texts"] as? [String] ?? []
                    let boxes = pruned["rec_boxes"] as? [[Double]] ?? []
                    let lb = extractPlainOCRBoxes(texts: texts, boxes: boxes)
                    if !lb.isEmpty { chunkPagesBoxes.append((p, lb)) }
                }
            }
        }
        let bookBaseline = LocalFontClassifier.buildBookBaseline(pdfURL: pdfURL, pagesBoxes: chunkPagesBoxes)

        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let resultObj = root["result"] as? [String: Any] else { continue }

            if let layoutResults = resultObj["layoutParsingResults"] as? [[String: Any]] {
                for res in layoutResults {
                    let currentPage = startPageNum + pageOffset
                    pageOffset += 1

                    let mdObj = res["markdown"] as? [String: Any] ?? [:]
                    let mdText = mdObj["text"] as? String ?? ""
                    let imgMap = mdObj["images"] as? [String: String] ?? [:]
                    let pruned = res["prunedResult"] as? [String: Any] ?? [:]
                    let layoutBoxes = extractLayoutBoxes(from: pruned)

                    var downloadedImages: [String: Data] = [:]
                    for (relPath, remoteURLStr) in imgMap {
                        if let imgData = await downloadImageData(urlString: remoteURLStr, bypassSystemProxy: bypassSystemProxy) {
                            downloadedImages[relPath] = imgData
                        }
                    }

                    let (rawPageBlocks, pageFootnotes, insertedImgs) = parsePaddleMarkdownPage(
                        mdText,
                        imagesByRelPath: downloadedImages,
                        pageNum: currentPage,
                        layoutBoxes: layoutBoxes,
                        previousFootnotes: &allFootnotes,
                        enableFootnotes: enableFootnotes
                    )
                    let enrichedBlocks = LocalFontClassifier.enrichPageBlocks(
                        blocks: rawPageBlocks,
                        pageNum: currentPage,
                        pdfURL: pdfURL,
                        layoutBoxes: layoutBoxes,
                        bookBaseline: bookBaseline
                    )
                    allBlocks.append(contentsOf: enrichedBlocks)
                    if enableFootnotes {
                        allFootnotes.append(contentsOf: pageFootnotes)
                    }
                    imageCount += insertedImgs
                }
            } else if let ocrResults = resultObj["ocrResults"] as? [[String: Any]] {
                for res in ocrResults {
                    let currentPage = startPageNum + pageOffset
                    pageOffset += 1

                    let pruned = res["prunedResult"] as? [String: Any] ?? [:]
                    let texts = pruned["rec_texts"] as? [String] ?? []
                    let boxes = pruned["rec_boxes"] as? [[Double]] ?? []
                    let (rawPageBlocks, pageFootnotes) = parsePlainOCRPage(
                        texts: texts,
                        boxes: boxes,
                        pageNum: currentPage,
                        previousFootnotes: &allFootnotes,
                        enableFootnotes: enableFootnotes
                    )
                    let layoutBoxes = extractPlainOCRBoxes(texts: texts, boxes: boxes)
                    let enrichedBlocks = LocalFontClassifier.enrichPageBlocks(
                        blocks: rawPageBlocks,
                        pageNum: currentPage,
                        pdfURL: pdfURL,
                        layoutBoxes: layoutBoxes,
                        bookBaseline: bookBaseline
                    )
                    allBlocks.append(contentsOf: enrichedBlocks)
                    if enableFootnotes {
                        allFootnotes.append(contentsOf: pageFootnotes)
                    }
                }
            }
        }

        return ChunkOCRResult(
            blocks: allBlocks,
            footnotes: enableFootnotes ? allFootnotes : [],
            imageCount: imageCount,
            parsedPages: pageOffset
        )
    }

    // MARK: - Markdown & Table & Image Parser for PaddleOCR-VL / PP-StructureV3

    static func parsePaddleMarkdownPage(
        _ markdown: String,
        imagesByRelPath: [String: Data],
        pageNum: Int,
        layoutBoxes: [LocalFontClassifier.PageLayoutBox] = [],
        previousFootnotes: inout [FootnoteItem],
        enableFootnotes: Bool = true
    ) -> (blocks: [ContentBlock], footnotes: [FootnoteItem], insertedImages: Int) {
        var blocks: [ContentBlock] = []
        var footnotes: [FootnoteItem] = []
        var insertedImages = 0
        var usedImagePaths = Set<String>()
        var inPageFootnoteZone = false

        func matchingLayoutBox(for text: String) -> LocalFontClassifier.PageLayoutBox? {
            let probe = String(text.prefix(16))
            guard !probe.isEmpty else { return nil }
            return layoutBoxes.first(where: { $0.text.contains(probe) || text.contains(String($0.text.prefix(16))) })
        }

        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "<table", with: "\n<table")
            .replacingOccurrences(of: "</table>", with: "</table>\n")

        let lines = normalized.components(separatedBy: "\n")
        var idx = 0

        while idx < lines.count {
            let raw = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            idx += 1
            if raw.isEmpty { continue }

            if raw.lowercased().hasPrefix("<table") {
                inPageFootnoteZone = false
                var htmlBuf = raw
                while !htmlBuf.lowercased().contains("</table>") && idx < lines.count {
                    htmlBuf += "\n" + lines[idx]
                    idx += 1
                }
                let rows = parseHTMLTableRows(htmlBuf)
                if !rows.isEmpty {
                    let summaryText = rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
                    blocks.append(ContentBlock(
                        kind: .table,
                        text: summaryText,
                        tableRows: rows,
                        sourcePage: pageNum,
                        isFromOCR: true,
                        autoTagNote: "PaddleOCR 表格"
                    ))
                }
                continue
            }

            if raw.hasPrefix("|") && raw.hasSuffix("|") && raw.filter({ $0 == "|" }).count >= 3 {
                inPageFootnoteZone = false
                var tableLines = [raw]
                while idx < lines.count {
                    let nextLine = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if nextLine.hasPrefix("|") && nextLine.hasSuffix("|") {
                        tableLines.append(nextLine)
                        idx += 1
                    } else {
                        break
                    }
                }
                let rows = parseMarkdownPipeTable(tableLines)
                if !rows.isEmpty {
                    let summaryText = rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
                    blocks.append(ContentBlock(
                        kind: .table,
                        text: summaryText,
                        tableRows: rows,
                        sourcePage: pageNum,
                        isFromOCR: true,
                        autoTagNote: "PaddleOCR 表格"
                    ))
                }
                continue
            }

            if let imgRef = extractImageReference(from: raw) {
                inPageFootnoteZone = false
                if let imgData = resolveImageData(path: imgRef.path, in: imagesByRelPath) {
                    usedImagePaths.insert(imgRef.path)
                    blocks.append(ContentBlock(
                        kind: .image,
                        text: "",
                        imageData: imgData,
                        imageCaption: (imgRef.alt.isEmpty || TextFidelityEngine.isAutoPlaceholderImageCaption(imgRef.alt)) ? nil : imgRef.alt,
                        sourcePage: pageNum,
                        isFromOCR: true,
                        autoTagNote: "PaddleOCR 自动插图"
                    ))
                    insertedImages += 1
                }
                continue
            }

            if raw.hasPrefix("# ") {
                inPageFootnoteZone = false
                let title = stripInlineHTMLTags(String(raw.dropFirst(2))).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty && !ClutterCleaner.isAncientCenterFoldNoise(title) {
                    blocks.append(ContentBlock(kind: .heading1, text: title, sourcePage: pageNum, isFromOCR: true))
                }
                continue
            }
            if raw.hasPrefix("## ") {
                inPageFootnoteZone = false
                let title = stripInlineHTMLTags(String(raw.dropFirst(3))).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty && !ClutterCleaner.isAncientCenterFoldNoise(title) {
                    blocks.append(ContentBlock(kind: .heading2, text: title, sourcePage: pageNum, isFromOCR: true))
                }
                continue
            }
            if raw.hasPrefix("### ") || raw.hasPrefix("#### ") {
                inPageFootnoteZone = false
                let title = stripInlineHTMLTags(raw.replacingOccurrences(of: #"^#{3,6}\s+"#, with: "", options: .regularExpression))
                    .trimmingCharacters(in: .whitespaces)
                if !title.isEmpty && !ClutterCleaner.isAncientCenterFoldNoise(title) {
                    blocks.append(ContentBlock(kind: .heading3, text: title, sourcePage: pageNum, isFromOCR: true))
                }
                continue
            }

            if raw.hasPrefix("> ") {
                inPageFootnoteZone = false
                let qText = stripInlineHTMLTags(String(raw.dropFirst(2))).trimmingCharacters(in: .whitespaces)
                if !qText.isEmpty {
                    blocks.append(ContentBlock(
                        kind: .kaitiQuote,
                        text: qText,
                        sourcePage: pageNum,
                        isFromOCR: true,
                        autoTagNote: "PaddleOCR 引文",
                        hasLayoutQuoteSignal: true
                    ))
                }
                continue
            }

            let cleaned = stripInlineHTMLTags(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if ClutterCleaner.isAncientCenterFoldNoise(cleaned) || ClutterCleaner.isGalleyProofSlug(cleaned) {
                continue
            }

            let box = matchingLayoutBox(for: cleaned)
            let isFootnoteBox = (box?.label.lowercased().contains("footnote") == true)
            let isBottomBox = (box.map { $0.normRect.minY > 0.70 } ?? false)

            // 1. Explicit footnote start (① / [1] / (1) / 注1： / bottom-area bare digit 1.)
            if let fn = PDFExtractionEngine.matchFootnoteStart(cleaned, allowBareDigit: isFootnoteBox || isBottomBox || inPageFootnoteZone) {
                inPageFootnoteZone = true
                if enableFootnotes {
                    footnotes.append(FootnoteItem(marker: fn.marker, text: fn.rest, sourcePage: pageNum))
                }
                continue
            }

            // 2. Cross-page footnote continuation
            if footnotes.isEmpty && (isFootnoteBox || isBottomBox),
               let prevLast = previousFootnotes.last,
               prevLast.sourcePage == pageNum - 1,
               FootnoteEngine.isLikelyIncompleteFootnote(prevLast.text) {
                if enableFootnotes {
                    if FootnoteEngine.stitchCrossPageFootnoteContinuation(previousPageFootnotes: &previousFootnotes, continuationText: cleaned) {
                        inPageFootnoteZone = true
                        continue
                    }
                } else {
                    inPageFootnoteZone = true
                    continue
                }
            }

            // 3. Multi-line footnote continuation within the same page
            if inPageFootnoteZone && (isFootnoteBox || isBottomBox || box == nil) {
                if enableFootnotes && !footnotes.isEmpty {
                    let lastIdx = footnotes.count - 1
                    footnotes[lastIdx].text = PDFExtractionEngine.joinLineTexts(footnotes[lastIdx].text, cleaned)
                }
                continue
            }

            inPageFootnoteZone = false

            if cleaned.count <= 60 && cleaned.range(of: #"^(图|表|Figure|Table)\s*[0-9一二三四五六七八九十]"#, options: .regularExpression) != nil {
                blocks.append(ContentBlock(kind: .caption, text: cleaned, sourcePage: pageNum, isFromOCR: true))
                continue
            }

            blocks.append(ContentBlock(
                kind: .paragraph,
                text: cleaned,
                sourcePage: pageNum,
                isFromOCR: true
            ))
        }

        // Harvest footnote blocks from `prunedResult.parsing_res_list` ONLY when `enableFootnotes == true`
        if enableFootnotes {
            let sortedLayoutBoxes = layoutBoxes.sorted { a, b in
                if abs(a.normRect.minY - b.normRect.minY) > 0.015 {
                    return a.normRect.minY < b.normRect.minY
                }
                return a.normRect.minX < b.normRect.minX
            }
            for box in sortedLayoutBoxes {
                let lbl = box.label.lowercased()
                let isExplicitFootnote = lbl.contains("footnote") || lbl == "note"
                let isBottomCandidate = (lbl == "footer" || lbl == "aside_text" || lbl == "text") && box.normRect.minY > 0.65
                guard isExplicitFootnote || isBottomCandidate else { continue }

                let boxProbe = String(box.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(18))
                if !isExplicitFootnote && !boxProbe.isEmpty && blocks.contains(where: { $0.text.contains(boxProbe) }) {
                    continue
                }
                if !isExplicitFootnote {
                    let hasFnStart = PDFExtractionEngine.matchFootnoteStart(box.text, allowBareDigit: true) != nil
                    let isCrossPageCont = footnotes.isEmpty
                        && (previousFootnotes.last?.sourcePage == pageNum - 1)
                        && previousFootnotes.last.map({ FootnoteEngine.isLikelyIncompleteFootnote($0.text) }) == true
                    guard hasFnStart || isCrossPageCont else { continue }
                }

                FootnoteEngine.parseFootnoteBlockText(
                    box.text,
                    pageNum: pageNum,
                    isExplicitFootnoteLabel: isExplicitFootnote,
                    existingPageFootnotes: &footnotes,
                    previousFootnotes: &previousFootnotes
                )
            }
        }

        // Tokenize OR strip inline footnote markers depending on `enableFootnotes`
        let pageMarkers = Set(footnotes.map { PDFExtractionEngine.normalizeCircledNumber($0.marker) })
        for i in blocks.indices where blocks[i].kind == .paragraph || blocks[i].kind.isKaiti {
            if enableFootnotes {
                blocks[i].text = FootnoteEngine.tokenizePageInlineFootnotes(
                    blocks[i].text,
                    pageNum: pageNum,
                    knownPageMarkers: pageMarkers
                )
            } else {
                blocks[i].text = FootnoteEngine.stripInlineFootnoteMarkers(from: blocks[i].text)
            }
        }

        for (relPath, imgData) in imagesByRelPath.sorted(by: { $0.key < $1.key }) {
            if !usedImagePaths.contains(relPath) {
                blocks.append(ContentBlock(
                    kind: .image,
                    text: "",
                    imageData: imgData,
                    imageCaption: nil,
                    sourcePage: pageNum,
                    isFromOCR: true,
                    autoTagNote: "PaddleOCR 自动插图"
                ))
                insertedImages += 1
            }
        }

        return (blocks, enableFootnotes ? footnotes : [], insertedImages)
    }

    // MARK: - Plain OCR Parser for PP-OCRv6 / PP-OCRv5 (Auto Vertical/Ancient RTL + Double-Row Inline Annotation Support)

    static func parsePlainOCRPage(
        texts: [String],
        boxes: [[Double]],
        pageNum: Int,
        previousFootnotes: inout [FootnoteItem],
        enableFootnotes: Bool = true
    ) -> (blocks: [ContentBlock], footnotes: [FootnoteItem]) {
        guard !texts.isEmpty else { return ([], []) }

        let validBoxes = boxes.filter { $0.count >= 4 }
        let minLeft = validBoxes.map { $0[0] }.min() ?? 0
        let maxRight = validBoxes.map { $0[2] }.max() ?? 1000
        let maxBottom = validBoxes.map { $0[3] }.max() ?? 1000
        let pageWidth = max(1, maxRight - minLeft)

        // Automatic background detection for vertical/ancient books (影印古籍 / 竖版专著 -> 现代横排)
        var verticalBoxCount = 0
        var boxItems: [(text: String, x1: Double, y1: Double, x2: Double, y2: Double)] = []
        for (i, raw) in texts.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let b = (i < boxes.count && boxes[i].count >= 4) ? boxes[i] : [minLeft, Double(i) * 20, maxRight, Double(i + 1) * 20]
            let w = max(1, b[2] - b[0])
            let h = max(1, b[3] - b[1])
            if h > w * 2.0 && line.count >= 3 {
                verticalBoxCount += 1
            }
            boxItems.append((line, b[0], b[1], b[2], b[3]))
        }

        if boxItems.count >= 4 && Double(verticalBoxCount) / Double(boxItems.count) >= 0.50 {
            // Vertical / Ancient book mode: strip center-fold (版心/中缝), sort right-to-left, normalize 双行小字夹注
            let widths = boxItems.map { max(1, $0.x2 - $0.x1) }.sorted()
            let medianColW = widths[widths.count / 2]
            let filtered = boxItems.filter { item in
                let centerX = ((item.x1 + item.x2) * 0.5 - minLeft) / pageWidth
                let isCenterFoldBand = centerX > 0.44 && centerX < 0.56 && item.text.count <= 16
                if ClutterCleaner.isAncientCenterFoldNoise(item.text) { return false }
                if isCenterFoldBand && (
                    item.text.range(of: #"^[一二三四五六七八九十百千万卷第叶頁页\d\s·•]+$"#, options: .regularExpression) != nil
                    || item.text.range(of: #"(?:卷[一二三四五六七八九十百千万\d]+|第?[一二三四五六七八九十百千万\d]+[叶頁页])$"#, options: .regularExpression) != nil
                ) {
                    return false
                }
                return true
            }
            let rtlSorted = filtered.sorted { a, b in
                let ax = (a.x1 + a.x2) * 0.5
                let bx = (b.x1 + b.x2) * 0.5
                if abs(ax - bx) > max(medianColW * 0.55, pageWidth * 0.022) {
                    return ax > bx // Right column first!
                }
                return a.y1 < b.y1
            }
            var joinedCols: [String] = []
            var idx = 0
            while idx < rtlSorted.count {
                let cur = rtlSorted[idx]
                let curW = cur.x2 - cur.x1
                // Detect double-row small-character inline annotation (双行小字夹注: narrower column width < 0.68x median)
                if curW < medianColW * 0.68 && cur.text.count >= 2 {
                    var noteBuf = cur.text
                    var j = idx + 1
                    while j < rtlSorted.count {
                        let nxt = rtlSorted[j]
                        let nxtW = nxt.x2 - nxt.x1
                        let closeX = abs(((nxt.x1 + nxt.x2) * 0.5) - ((cur.x1 + cur.x2) * 0.5)) < medianColW * 1.1
                        if nxtW < medianColW * 0.68 && closeX {
                            noteBuf += nxt.text
                            j += 1
                        } else {
                            break
                        }
                    }
                    joinedCols.append("（\(noteBuf)）")
                    idx = j
                } else {
                    joinedCols.append(cur.text)
                    idx += 1
                }
            }
            let combined = joinedCols.joined()
            let finalText = enableFootnotes
                ? FootnoteEngine.tokenizePageInlineFootnotes(combined, pageNum: pageNum, knownPageMarkers: [])
                : FootnoteEngine.stripInlineFootnoteMarkers(from: combined)
            let blocks = finalText.isEmpty ? [] : [ContentBlock(kind: .paragraph, text: finalText, sourcePage: pageNum, isFromOCR: true, autoTagNote: "古籍竖排转横排")]
            return (blocks, [])
        }

        var blocks: [ContentBlock] = []
        var footnotes: [FootnoteItem] = []
        var currentPara = ""
        var currentParaMinY: Double = 0
        var prevRightEdge: Double = 0

        func flushPara() {
            let trimmed = currentPara.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if ClutterCleaner.isGalleyProofSlug(trimmed) || ClutterCleaner.isAncientCenterFoldNoise(trimmed) {
                currentPara = ""
                return
            }
            let isBottom = maxBottom > 1 && (currentParaMinY / maxBottom) > 0.72
            if let fn = PDFExtractionEngine.matchFootnoteStart(trimmed, allowBareDigit: isBottom) {
                if enableFootnotes {
                    footnotes.append(FootnoteItem(marker: fn.marker, text: fn.rest, sourcePage: pageNum))
                }
            } else if footnotes.isEmpty && isBottom,
                      let prevLast = previousFootnotes.last,
                      prevLast.sourcePage == pageNum - 1,
                      FootnoteEngine.isLikelyIncompleteFootnote(prevLast.text) {
                if enableFootnotes {
                    _ = FootnoteEngine.stitchCrossPageFootnoteContinuation(previousPageFootnotes: &previousFootnotes, continuationText: trimmed)
                }
            } else {
                blocks.append(ContentBlock(
                    kind: .paragraph,
                    text: trimmed,
                    sourcePage: pageNum,
                    isFromOCR: true
                ))
            }
            currentPara = ""
        }

        for (i, raw) in texts.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let box = i < boxes.count && boxes[i].count >= 4 ? boxes[i] : nil
            let x1 = box?[0] ?? minLeft
            let y1 = box?[1] ?? 0
            let x2 = box?[2] ?? maxRight

            let hasIndent = (x1 - minLeft) > pageWidth * 0.035
            let prevEndsSentence = currentPara.last.map { "。！？.!?：:”.」』".contains($0) } ?? true
            let prevNearRight = (maxRight - prevRightEdge) < pageWidth * 0.14

            if currentPara.isEmpty {
                currentPara = line
                currentParaMinY = y1
            } else if hasIndent || (prevEndsSentence && !prevNearRight) {
                flushPara()
                currentPara = line
                currentParaMinY = y1
            } else {
                currentPara = PDFExtractionEngine.joinLineTexts(currentPara, line)
            }
            prevRightEdge = x2
        }
        flushPara()

        let pageMarkers = Set(footnotes.map { PDFExtractionEngine.normalizeCircledNumber($0.marker) })
        for i in blocks.indices {
            if enableFootnotes {
                blocks[i].text = FootnoteEngine.tokenizePageInlineFootnotes(
                    blocks[i].text,
                    pageNum: pageNum,
                    knownPageMarkers: pageMarkers
                )
            } else {
                blocks[i].text = FootnoteEngine.stripInlineFootnoteMarkers(from: blocks[i].text)
            }
        }

        return (blocks, enableFootnotes ? footnotes : [])
    }

    // MARK: - Helpers

    private static func parseDouble(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        return nil
    }

    /// 从 PaddleOCR-VL / PP-StructureV3 的 `prunedResult.parsing_res_list` 提取归一化坐标框，供本地楷体/仿宋识别器使用
    private static func extractLayoutBoxes(from prunedResult: [String: Any]) -> [LocalFontClassifier.PageLayoutBox] {
        guard let list = prunedResult["parsing_res_list"] as? [[String: Any]], !list.isEmpty else { return [] }

        var rawItems: [(text: String, x1: Double, y1: Double, x2: Double, y2: Double, label: String)] = []
        var maxX: Double = parseDouble(prunedResult["width"]) ?? 0
        var maxY: Double = parseDouble(prunedResult["height"]) ?? 0

        for item in list {
            let text = (item["block_content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let label = item["block_label"] as? String ?? ""
            if let bboxAny = item["block_bbox"] as? [Any], bboxAny.count >= 4,
               let x1 = parseDouble(bboxAny[0]), let y1 = parseDouble(bboxAny[1]),
               let x2 = parseDouble(bboxAny[2]), let y2 = parseDouble(bboxAny[3]),
               x2 > x1, y2 > y1 {
                rawItems.append((text, x1, y1, x2, y2, label))
                if x2 > maxX { maxX = x2 }
                if y2 > maxY { maxY = y2 }
            }
        }
        guard !rawItems.isEmpty, maxX > 1, maxY > 1 else { return [] }
        return rawItems.map { it in
            let rect = CGRect(
                x: max(0, min(1, it.x1 / maxX)),
                y: max(0, min(1, it.y1 / maxY)),
                width: max(0, min(1, (it.x2 - it.x1) / maxX)),
                height: max(0, min(1, (it.y2 - it.y1) / maxY))
            )
            return LocalFontClassifier.PageLayoutBox(text: it.text, normRect: rect, label: it.label)
        }
    }

    private static func extractPlainOCRBoxes(texts: [String], boxes: [[Double]]) -> [LocalFontClassifier.PageLayoutBox] {
        guard !texts.isEmpty, !boxes.isEmpty else { return [] }
        let valid = boxes.filter { $0.count >= 4 }
        let maxX = valid.map { $0[2] }.max() ?? 0
        let maxY = valid.map { $0[3] }.max() ?? 0
        guard maxX > 1, maxY > 1 else { return [] }
        var out: [LocalFontClassifier.PageLayoutBox] = []
        for i in 0..<min(texts.count, boxes.count) {
            let b = boxes[i]
            guard b.count >= 4, b[2] > b[0], b[3] > b[1] else { continue }
            let rect = CGRect(
                x: max(0, min(1, b[0] / maxX)),
                y: max(0, min(1, b[1] / maxY)),
                width: max(0, min(1, (b[2] - b[0]) / maxX)),
                height: max(0, min(1, (b[3] - b[1]) / maxY))
            )
            out.append(LocalFontClassifier.PageLayoutBox(text: texts[i], normRect: rect, label: "text"))
        }
        return out
    }

    private static func normalizedJobURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? defaultJobURL : trimmed
    }

    private static func parseFlexInt(_ any: Any?) -> Int {
        if let v = any as? Int { return v }
        if let s = any as? String, let v = Int(s) { return v }
        if let d = any as? Double { return Int(d) }
        return 0
    }

    private static func downloadImageData(urlString: String, bypassSystemProxy: Bool) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 45
        guard let (data, response) = try? await performPaddleRequest(req, bypassSystemProxy: bypassSystemProxy),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              data.count > 256 else {
            return nil
        }
        if let nsImg = NSImage(data: data),
           let tiff = nsImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            return jpeg
        }
        return data
    }

    private static func extractImageReference(from line: String) -> (alt: String, path: String)? {
        if let rx = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)]+)\)"#),
           let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let rAlt = Range(m.range(at: 1), in: line),
           let rPath = Range(m.range(at: 2), in: line) {
            return (String(line[rAlt]).trimmingCharacters(in: .whitespaces),
                    String(line[rPath]).trimmingCharacters(in: .whitespaces))
        }
        if let rx = try? NSRegularExpression(pattern: #"<img[^>]*src=["']([^"']+)["'][^>]*>"#, options: .caseInsensitive),
           let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let rPath = Range(m.range(at: 1), in: line) {
            return ("", String(line[rPath]).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func resolveImageData(path: String, in map: [String: Data]) -> Data? {
        if let direct = map[path] { return direct }
        let cleaned = path.replacingOccurrences(of: "./", with: "")
        if let direct = map[cleaned] { return direct }
        let lastName = (cleaned as NSString).lastPathComponent
        return map.first(where: { ($0.key as NSString).lastPathComponent == lastName })?.value
    }

    private static func parseHTMLTableRows(_ html: String) -> [[String]] {
        var rows: [[String]] = []
        guard let trRx = try? NSRegularExpression(pattern: #"<tr[^>]*>([\s\S]*?)</tr>"#, options: .caseInsensitive),
              let tdRx = try? NSRegularExpression(pattern: #"<t[dh][^>]*>([\s\S]*?)</t[dh]>"#, options: .caseInsensitive) else {
            return []
        }
        for tr in trRx.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(tr.range(at: 1), in: html) else { continue }
            let rowStr = String(html[r])
            var cells: [String] = []
            for td in tdRx.matches(in: rowStr, range: NSRange(rowStr.startIndex..., in: rowStr)) {
                if let cr = Range(td.range(at: 1), in: rowStr) {
                    cells.append(stripInlineHTMLTags(String(rowStr[cr])).trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        return rows
    }

    private static func parseMarkdownPipeTable(_ lines: [String]) -> [[String]] {
        var rows: [[String]] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "| "))
            if trimmed.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "|", with: "").replacingOccurrences(of: ":", with: "").trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            let cells = trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            if !cells.isEmpty { rows.append(cells) }
        }
        return rows
    }

    private static func stripInlineHTMLTags(_ input: String) -> String {
        input.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
