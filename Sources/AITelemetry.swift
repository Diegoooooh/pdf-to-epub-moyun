import SwiftUI
import AppKit
import Foundation

// MARK: - Live AI Telemetry Models

struct AILogEntry: Identifiable, Equatable {
    enum Level {
        case info
        case send
        case success
        case warning
        case error

        var iconName: String {
            switch self {
            case .info: return "info.circle.fill"
            case .send: return "paperplane.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }

        var color: Color {
            switch self {
            case .info: return .secondary
            case .send: return .blue
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }
    }

    let id: UUID = UUID()
    let timestamp: Date = Date()
    let level: Level
    let message: String
    var isVerbose: Bool = false

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var formattedTime: String {
        Self.timeFmt.string(from: timestamp)
    }
}

struct AITokenUsage: Equatable {
    var promptTokens: Int = 0
    var cacheHitTokens: Int = 0
    var completionTokens: Int = 0
}

struct AILiveStats: Equatable {
    var modeTitle: String = "AI 处理中"
    var providerAndModel: String = ""
    var concurrency: Int = 3
    var completedBatches: Int = 0
    var totalBatches: Int = 0
    var processedChars: Int = 0
    var totalChars: Int = 0
    var chaptersDetected: Int = 0
    var clutterRemoved: Int = 0
    var kaitiTagged: Int = 0
    var footnotesPaired: Int = 0
    var retriedBatches: Int = 0
    var promptTokens: Int = 0
    var cacheHitTokens: Int = 0
    var completionTokens: Int = 0
    var startedAt: Date = Date()
    var lastActivityAt: Date = Date()
    var currentStepText: String = "准备连接 AI 接口..."

    var progressFraction: Double {
        guard totalBatches > 0 else { return 0.04 }
        return max(0.03, min(1.0, Double(completedBatches) / Double(totalBatches)))
    }

    var cacheHitRatePercent: Int {
        guard promptTokens > 0 else { return 0 }
        return min(100, Int((Double(cacheHitTokens) / Double(promptTokens) * 100.0).rounded()))
    }
}

enum AITelemetryEvent {
    case started(totalBatches: Int, totalChars: Int, resumedCompleted: Int, concurrency: Int)
    case batchSending(batchIndex: Int, totalBatches: Int, pageRange: String, charCount: Int, isWarmup: Bool)
    case batchSucceeded(
        batchIndex: Int,
        totalBatches: Int,
        durationSec: Double,
        addedChars: Int,
        newChapters: Int,
        removedClutter: Int,
        kaitiAdded: Int,
        footnotesAdded: Int,
        fixesApplied: Int,
        mergesApplied: Int,
        chapterTitles: [String],
        usage: AITokenUsage
    )
    case batchRetrying(batchIndex: Int, attempt: Int, reason: String)
    case info(String)
}

// MARK: - Independent Movable & Collapsible AI Progress Window Controller

@MainActor
final class AILiveMonitorWindowController: NSObject, NSWindowDelegate {
    static let shared = AILiveMonitorWindowController()

    private var window: NSWindow?
    private var hostingController: NSHostingController<AnyView>?
    private weak var activeVM: AppViewModel?

    func show(vm: AppViewModel) {
        self.activeVM = vm
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = AnyView(
            AILiveMonitorWindowContent(vm: vm) { [weak self] targetContentSize in
                self?.resizeWindowPreservingTopLeft(toContentSize: targetContentSize)
            }
        )
        let host = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.contentViewController = host
        win.title = "墨韵精排进度"
        win.titleVisibility = .visible
        win.titlebarAppearsTransparent = false
        win.isMovableByWindowBackground = true
        win.level = .normal
        win.isReleasedWhenClosed = false
        win.backgroundColor = .windowBackgroundColor
        win.isOpaque = true
        win.delegate = self
        win.center()

        self.hostingController = host
        self.window = win
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.delegate = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        hostingController = nil
        activeVM = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let vm = activeVM, vm.isAIPolishing else { return true }
        let alert = NSAlert()
        alert.messageText = "是否暂停精排并保存当前进度？"
        alert.informativeText = "已完成的批次均已自动落盘保存，随时可点击顶部「断点续传」接着处理剩余部分。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "继续精排")
        alert.addButton(withTitle: "暂停并保存进度")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertSecondButtonReturn {
                Task { @MainActor in
                    vm.cancelAIPolish()
                }
            }
        }
        return false
    }

    private func resizeWindowPreservingTopLeft(toContentSize contentSize: CGSize) {
        guard let win = window else { return }
        let targetFrameSize = win.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        let oldFrame = win.frame
        let newOriginY = oldFrame.maxY - targetFrameSize.height
        let newFrame = NSRect(x: oldFrame.origin.x, y: newOriginY, width: targetFrameSize.width, height: targetFrameSize.height)
        win.setFrame(newFrame, display: true, animate: true)
    }
}

struct AILiveMonitorWindowContent: View {
    @ObservedObject var vm: AppViewModel
    let onResizeRequest: (CGSize) -> Void
    @State private var isCollapsed: Bool = false

    var body: some View {
        Group {
            if isCollapsed {
                collapsedMiniBar
            } else {
                AILiveMonitorOverlayView(
                    stats: vm.aiLiveStats,
                    logs: vm.aiLiveLogs,
                    onCancel: { vm.cancelAIPolish() },
                    onCollapse: {
                        isCollapsed = true
                        onResizeRequest(CGSize(width: 390, height: 68))
                    }
                )
            }
        }
    }

    private var collapsedMiniBar: some View {
        let stats = vm.aiLiveStats
        return HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(stats.modeTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if stats.totalBatches > 0 {
                        Text("\(stats.completedBatches)/\(stats.totalBatches) 批")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.purple)
                    }
                }
                ProgressView(value: stats.progressFraction)
                    .progressViewStyle(.linear)
            }

            Button {
                isCollapsed = false
                onResizeRequest(CGSize(width: 660, height: 500))
            } label: {
                Label("展开", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 390, height: 68)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Live AI Activity Monitor Content (Stopwatch + Cache Hit % + Token Usage + Auto-Scrolling Timeline)

struct AILiveMonitorOverlayView: View {
    let stats: AILiveStats
    let logs: [AILogEntry]
    let onCancel: () -> Void
    var onCollapse: (() -> Void)? = nil
    @State private var showDetailedLogs: Bool = false

    private var displayedLogs: [AILogEntry] {
        showDetailedLogs ? logs : logs.filter { !$0.isVerbose }
    }

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let totalElapsed = max(0, Int(context.date.timeIntervalSince(stats.startedAt)))
                let idleElapsed = max(0, Int(context.date.timeIntervalSince(stats.lastActivityAt)))

                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(stats.modeTitle)
                                .font(.system(size: 14, weight: .semibold))
                            Text("差异指令 · \(stats.concurrency) 路并发")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.14))
                                .foregroundStyle(.purple)
                                .clipShape(Capsule())
                        }
                        Text(stats.providerAndModel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("总耗时 \(formatSeconds(totalElapsed))")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Text("距上次返回 \(idleElapsed)s")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(idleElapsed > 30 ? .orange : .secondary)
                    }

                    if let onCollapse = onCollapse {
                        Button {
                            onCollapse()
                        } label: {
                            Label("收起", systemImage: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("收起为迷你进度条")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(nsColor: .controlBackgroundColor))
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(stats.currentStepText)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                    Spacer()
                    if stats.totalBatches > 0 {
                        Text("已完成 \(stats.completedBatches) / \(stats.totalBatches) 批")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.purple)
                    }
                }

                ProgressView(value: stats.progressFraction)
                    .progressViewStyle(.linear)

                // Dedicated DeepSeek / AI Cache Status Bar (visually distinct from OCR logs)
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.shield.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(stats.cacheHitRatePercent >= 50 ? .green : .teal)
                        Text("AI 缓存命中")
                            .font(.system(size: 11, weight: .semibold))
                        Text("\(stats.cacheHitRatePercent)%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(stats.cacheHitRatePercent >= 50 ? .green : .teal)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.16))
                            Capsule()
                                .fill(stats.cacheHitRatePercent >= 50 ? Color.green : Color.teal)
                                .frame(width: max(4, geo.size.width * CGFloat(stats.cacheHitRatePercent) / 100.0))
                        }
                    }
                    .frame(width: 76, height: 6)

                    Divider().frame(height: 14)

                    Text("命中 \(formatTokens(stats.cacheHitTokens)) / 输入 \(formatTokens(stats.promptTokens))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text("输出 \(formatTokens(stats.completionTokens))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.purple)

                    Spacer(minLength: 0)

                    if stats.retriedBatches > 0 {
                        statPill("重试", "\(stats.retriedBatches)", .orange)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.teal.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.teal.opacity(0.24), lineWidth: 1)
                        )
                )

                // Row 2: Content Edit Telemetry
                HStack(spacing: 8) {
                    statPill("已处理字数", "\(stats.processedChars)/\(max(stats.processedChars, stats.totalChars))", .secondary)
                    if stats.chaptersDetected > 0 {
                        statPill("已分章", "\(stats.chaptersDetected)", .indigo)
                    }
                    if stats.clutterRemoved > 0 {
                        statPill("删杂余", "\(stats.clutterRemoved)", .orange)
                    }
                    if stats.kaitiTagged > 0 {
                        statPill("楷体", "\(stats.kaitiTagged)", .teal)
                    }
                    if stats.footnotesPaired > 0 {
                        statPill("弹窗注", "\(stats.footnotesPaired)", .green)
                    }
                    Spacer()
                }
            }
            .padding(14)

            Divider()

            // Log Mode Switcher Bar (Clean Summary vs Detailed Debug Logs)
            HStack(spacing: 8) {
                Picker("", selection: $showDetailedLogs) {
                    Text("清爽进度").tag(false)
                    Text("详细日志 (\(logs.count))").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
                .controlSize(.small)

                Spacer()

                Text(showDetailedLogs ? "显示全部接口与轮询明细" : "仅显示关键进度与精排汇总")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(displayedLogs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.formattedTime)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                Image(systemName: entry.level.iconName)
                                    .font(.caption)
                                    .foregroundStyle(entry.level.color)
                                    .padding(.top, 1)
                                Text(entry.message)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .id(entry.id)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 205)
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: displayedLogs.count) { _, _ in
                    if let lastID = displayedLogs.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Text("每完成 1 批自动落盘保存断点，随时暂停或中断均不丢已付费进度。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("暂停并保留已完进度", role: .destructive) {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 660)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func statPill(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(color)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.10))
        .clipShape(Capsule())
    }

    private func formatSeconds(_ secs: Int) -> String {
        let m = secs / 60
        let s = secs % 60
        return m > 0 ? String(format: "%dm %02ds", m, s) : "\(s)s"
    }

    private func formatTokens(_ n: Int) -> String {
        if n >= 1000 {
            return String(format: "%.1fk", Double(n) / 1000.0)
        }
        return "\(n)"
    }
}

// MARK: - Post-Run AI Log History Sheet

struct AILogHistorySheetView: View {
    let title: String
    let logs: [AILogEntry]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("最近一次 AI 调用详细日志（共 \(logs.count) 条）", systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if logs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.alignleft")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("暂无 AI 调用日志")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(logs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.formattedTime)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 60, alignment: .leading)
                                Image(systemName: entry.level.iconName)
                                    .font(.caption)
                                    .foregroundStyle(entry.level.color)
                                    .padding(.top, 1)
                                Text(entry.message)
                                    .font(.system(size: 12))
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: 660, height: 430)
    }
}

// MARK: - PDF Import Options Confirmation Sheet

struct PDFImportOptionsSheetView: View {
    @ObservedObject var vm: AppViewModel
    let pdfURL: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("选择导入模式", systemImage: "doc.badge.gearshape")
                    .font(.headline)
                Spacer()
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.richtext")
                        .font(.title3)
                        .foregroundStyle(.teal)
                    Text(pdfURL.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }

                VStack(spacing: 8) {
                    ForEach(PDFImportMode.allCases) { mode in
                        let isSelected = (vm.selectedImportMode == mode)
                        Button {
                            vm.selectedImportMode = mode
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(isSelected ? (mode == .offlineOnly ? .teal : .purple) : .secondary)
                                Image(systemName: mode.iconName)
                                    .frame(width: 18)
                                    .foregroundStyle(mode == .offlineOnly ? .teal : .purple)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(mode.shortTag)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(isSelected ? Color.purple.opacity(0.08) : Color.secondary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(isSelected ? Color.purple.opacity(0.45) : Color.secondary.opacity(0.15), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if vm.selectedImportMode != .offlineOnly {
                    HStack(spacing: 8) {
                        let ocrReady = vm.geminiConfig.hasActiveOCRKey
                        Image(systemName: ocrReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(ocrReady ? .green : .orange)
                        Text("OCR：\(ocrReady ? vm.geminiConfig.activeOCRDisplayName : "未配置")  |  精排：\(vm.geminiConfig.hasTextKey ? vm.geminiConfig.modelName : "未配置")")
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Button("API 设置") {
                            vm.preferredAPISettingsTab = ocrReady ? 1 : 0
                            vm.showGeminiSettingsSheet = true
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)

            Divider()

            HStack {
                Button("取消", role: .cancel) {
                    vm.pendingImportPDFURL = nil
                    dismiss()
                }
                Spacer()
                Button {
                    let target = pdfURL
                    let mode = vm.selectedImportMode
                    vm.pendingImportPDFURL = nil
                    dismiss()
                    vm.startPDFImport(from: target, mode: mode)
                } label: {
                    Label("开始导入", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 480)
    }
}
