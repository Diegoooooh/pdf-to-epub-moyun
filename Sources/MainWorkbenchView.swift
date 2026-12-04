import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainWorkbenchView: View {
    @StateObject private var vm = AppViewModel()
    @State private var isDropTargeted: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if vm.project != nil {
                    HSplitView {
                        LeftSidebarView(vm: vm)
                        CenterEditorView(vm: vm)
                        RightKindlePreviewView(vm: vm)
                    }
                } else {
                    WelcomeLibraryView(vm: vm, isDropTargeted: $isDropTargeted)
                }

                // Bottom Status Banner (with AI Log viewer button)
                if let banner = vm.statusBannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        if let dcp = vm.activeDualCheckpoint {
                            Button {
                                vm.resumeCheckpointTask()
                            } label: {
                                Label("断点续传（剩余 \(dcp.remainingCount)/\(dcp.totalChunks) 批）", systemImage: "play.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.mini)
                        } else if let cp = vm.activeCheckpoint {
                            Button {
                                vm.resumeCheckpointTask()
                            } label: {
                                Label("断点续传（剩余 \(cp.remainingCount)/\(cp.totalBatches) 批）", systemImage: "play.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.mini)
                        }
                        if !vm.aiLiveLogs.isEmpty {
                            Button {
                                vm.showAILogHistorySheet = true
                            } label: {
                                Label("查看 AI 日志 (\(vm.aiLiveLogs.count))", systemImage: "list.bullet.rectangle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Button {
                            vm.statusBannerMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(Divider(), alignment: .top)
                }
            }
            .disabled(vm.isExtracting)
            .allowsHitTesting(!vm.isExtracting)

            // Local PDF / EPUB Extraction Progress Overlay
            if vm.isExtracting {
                ZStack {
                    Color.black.opacity(0.38)
                        .ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView(value: vm.extractionProgress.fraction)
                            .progressViewStyle(.linear)
                            .frame(width: 320)
                        Text(vm.extractionProgress.stageDescription)
                            .font(.system(size: 13, weight: .medium))
                        HStack(spacing: 14) {
                            Text("进度：\(vm.extractionProgress.currentPage) / \(vm.extractionProgress.totalPages) 页")
                            if vm.extractionProgress.ocrPagesProcessed > 0 {
                                Text("已离线 OCR：\(vm.extractionProgress.ocrPagesProcessed) 页")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 16)
                }
                .zIndex(10)
            }
        }
        .onChange(of: vm.isAIPolishing) { _, active in
            if active {
                NSApp.keyWindow?.makeFirstResponder(nil)
                AILiveMonitorWindowController.shared.show(vm: vm)
            } else {
                AILiveMonitorWindowController.shared.close()
            }
        }
        .onChange(of: vm.isExtracting) { _, active in
            if active { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        .background(SeamlessTitlebarWindowAccessor(isSeamless: vm.project == nil))
        .toolbarBackground(vm.project == nil ? .hidden : .automatic, for: .windowToolbar)
        .frame(minWidth: 1120, minHeight: 700)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if vm.project != nil {
                    Button {
                        vm.returnToWelcomeScreen()
                    } label: {
                        Label("启动页/历史", systemImage: "house")
                    }
                    .help("自动保存当前精修进度并返回启动页查看转换历史")
                }

                Button {
                    vm.openPDFPanel()
                } label: {
                    Label("导入 PDF/EPUB", systemImage: "doc.badge.plus")
                }
                .help("导入 PDF 电子书，或直接打开现有 EPUB 文件进行精修编辑")

                Button {
                    vm.showGeminiSettingsSheet = true
                } label: {
                    Label("API 设置", systemImage: "key.fill")
                }
                .help("随时配置或修改 DeepSeek / Gemini API Key 与模型")
            }

            ToolbarItemGroup(placement: .principal) {
                if vm.project != nil {
                    HStack(spacing: 6) {
                        Button {
                            vm.undo()
                        } label: {
                            Label("撤回", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(!vm.canUndo)
                        .keyboardShortcut("z", modifiers: [.command])
                        .help(vm.canUndo ? "撤回：\(vm.undoActionName) (⌘Z)" : "暂无可撤回的操作")

                        Button {
                            vm.redo()
                        } label: {
                            Label("前进", systemImage: "arrow.uturn.forward")
                        }
                        .disabled(!vm.canRedo)
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .help(vm.canRedo ? "前进恢复：\(vm.redoActionName) (⇧⌘Z)" : "暂无可前进的操作")

                        Divider().frame(height: 16)

                        Button {
                            vm.showGlobalFindReplaceSheet = true
                        } label: {
                            Label("查找替换", systemImage: "magnifyingglass.circle")
                        }
                        .keyboardShortcut("f", modifiers: [.command, .shift])
                        .help("全书查找与批量替换（⇧⌘F）")

                        Button {
                            vm.showClutterCleanupSheet = true
                        } label: {
                            Label("杂乱清理", systemImage: "sparkles.rectangle.stack")
                        }

                        Button {
                            vm.showQualityCheckSheet = true
                        } label: {
                            let issueCount = vm.project?.qualityIssues.count ?? 0
                            Label(issueCount > 0 ? "校对清单 (\(issueCount))" : "校对清单", systemImage: "checkmark.shield")
                        }
                        .tint((vm.project?.qualityIssues.contains(where: { $0.category == .fidelityBlocked || $0.category == .footnoteMismatch || $0.category == .numberingGap }) ?? false) ? .orange : .primary)

                        if let dcp = vm.activeDualCheckpoint {
                            Button {
                                vm.resumeCheckpointTask()
                            } label: {
                                Label("续传 (\(dcp.completedCount)/\(dcp.totalChunks))", systemImage: "play.circle.fill")
                            }
                            .tint(.orange)
                        } else if let cp = vm.activeCheckpoint {
                            Button {
                                vm.resumeCheckpointTask()
                            } label: {
                                Label("续传 (\(cp.completedCount)/\(cp.totalBatches))", systemImage: "play.circle.fill")
                            }
                            .tint(.orange)
                        }

                        Menu {
                            if let cp = vm.activeCheckpoint {
                                Button {
                                    vm.resumeCheckpointTask()
                                } label: {
                                    Label("继续未完成的 AI 任务（剩 \(cp.remainingCount)/\(cp.totalBatches) 批）", systemImage: "play.circle.fill")
                                }
                                Button("放弃旧断点缓存", role: .destructive) {
                                    vm.discardActiveCheckpoint()
                                }
                                Divider()
                            }
                            Button {
                                vm.aiPolishWholeBook()
                            } label: {
                                Label("AI 全文差异精修（自动分目录 + 引文 + 弹窗注释）", systemImage: "books.vertical")
                            }
                            Button {
                                vm.aiPolishCurrentChapter()
                            } label: {
                                Label("AI 精修当前章（分段 / 楷体引文 / 弹窗注释）", systemImage: "wand.and.sparkles")
                            }
                            if !vm.aiLiveLogs.isEmpty {
                                Divider()
                                Button {
                                    vm.showAILogHistorySheet = true
                                } label: {
                                    Label("查看最近一次 AI 详细日志...", systemImage: "list.bullet.rectangle")
                                }
                            }
                            Divider()
                            Button {
                                vm.showGeminiSettingsSheet = true
                            } label: {
                                Label("AI 接口设置（DeepSeek / Gemini）...", systemImage: "key.fill")
                            }
                        } label: {
                            Label("AI 精修", systemImage: "wand.and.sparkles")
                        }
                        .help("仅在调用 AI API 时对全文执行自动分目录、引文调整与弹窗注释修改")
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if vm.project != nil {
                    Button {
                        vm.showSettingsSheet = true
                    } label: {
                        Label("排版与楷体设置", systemImage: "slider.horizontal.3")
                    }

                    Button {
                        vm.exportEPUBPanel()
                    } label: {
                        Label("导出 Kindle EPUB", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("e", modifiers: [.command])
                }
            }
        }
        .sheet(isPresented: $vm.showSettingsSheet) {
            SettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showGlobalFindReplaceSheet) {
            GlobalFindReplaceSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showClutterCleanupSheet) {
            ClutterCleanupSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showQualityCheckSheet) {
            QualityCheckSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showGeminiSettingsSheet) {
            GeminiSettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showAILogHistorySheet) {
            AILogHistorySheetView(title: vm.aiLiveStats.modeTitle, logs: vm.aiLiveLogs)
        }
        .sheet(item: $vm.pdfCoverPickerTarget) { target in
            PDFCoverPagePickerSheet(vm: vm, target: target)
        }
        .sheet(isPresented: Binding(
            get: { vm.pendingImportPDFURL != nil },
            set: { if !$0 { vm.pendingImportPDFURL = nil } }
        )) {
            if let url = vm.pendingImportPDFURL {
                PDFImportOptionsSheetView(vm: vm, pdfURL: url)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil; vm.lastErrorIsAI = false } }
        )) {
            if vm.lastErrorIsAI {
                Button("修改 API 与模型设置") {
                    vm.errorMessage = nil
                    vm.lastErrorIsAI = false
                    vm.showGeminiSettingsSheet = true
                }
                Button("取消", role: .cancel) {
                    vm.errorMessage = nil
                    vm.lastErrorIsAI = false
                }
            } else {
                Button("好的", role: .cancel) { vm.errorMessage = nil }
            }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url else { return }
                let ext = url.pathExtension.lowercased()
                guard ext == "pdf" || ext == "epub" else { return }
                DispatchQueue.main.async {
                    vm.importDocument(from: url)
                }
            }
            return true
        }
        .onOpenURL { url in
            let ext = url.pathExtension.lowercased()
            if ext == "pdf" || ext == "epub" {
                vm.importDocument(from: url)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .moYunOpenExternalFile)) { note in
            if let url = note.object as? URL {
                MoYunAppDelegate.pendingOpenURL = nil
                vm.importDocument(from: url)
            }
        }
        .onAppear {
            if let pending = MoYunAppDelegate.pendingOpenURL {
                MoYunAppDelegate.pendingOpenURL = nil
                vm.importDocument(from: pending)
            }
        }
    }

    // MARK: - Minimal Two-Column Welcome Screen (3-Mode Import + History)

    private var welcomeDropView: some View {
        HStack(spacing: 24) {
            VStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .strokeBorder(
                                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.32),
                                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                                )
                        )

                    VStack(spacing: 18) {
                        VStack(spacing: 6) {
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.teal)
                            Text("墨韵EPUB")
                                .font(.system(size: 24, weight: .bold))
                        }

                        // Compact 3-Mode PDF Import Selector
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
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(isSelected ? (mode == .offlineOnly ? Color.teal.opacity(0.10) : Color.purple.opacity(0.10)) : Color.secondary.opacity(0.05))
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9)
                                            .stroke(isSelected ? (mode == .offlineOnly ? Color.teal.opacity(0.45) : Color.purple.opacity(0.45)) : Color.secondary.opacity(0.15), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                            }

                            if vm.selectedImportMode != .offlineOnly {
                                HStack(spacing: 6) {
                                    let ocrReady = vm.geminiConfig.hasActiveOCRKey
                                    let textReady = vm.geminiConfig.hasTextKey
                                    Image(systemName: ocrReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(ocrReady ? .green : .orange)
                                    Text("OCR：\(ocrReady ? vm.geminiConfig.activeOCRDisplayName : "未配置")  |  精排：\(textReady ? vm.geminiConfig.modelName : "未配置")")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("API 设置") {
                                        vm.preferredAPISettingsTab = ocrReady ? 1 : 0
                                        vm.showGeminiSettingsSheet = true
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption2)
                                }
                                .padding(.horizontal, 4)
                            }
                        }

                        Button {
                            vm.openPDFPanel()
                        } label: {
                            Label("打开 PDF / EPUB", systemImage: "folder.badge.plus")
                                .frame(minWidth: 180)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Text("支持拖拽 .pdf / .epub 到此")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                }
                .frame(maxWidth: 520, maxHeight: 490)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Right: Conversion History Panel
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("历史存档", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(vm.historyEntries.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                if vm.historyEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text("暂无历史存档")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(vm.historyEntries) { entry in
                                historyCard(entry)
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .frame(width: 420)
            .frame(maxHeight: 490)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func historyCard(_ entry: ConversionHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                if let data = entry.coverThumbnailData, let nsImg = NSImage(data: data) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.teal.opacity(0.12))
                        .overlay(
                            Image(systemName: "book.closed.fill")
                                .foregroundStyle(.teal)
                        )
                }
            }
            .frame(width: 46, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)))

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if entry.lastExportedEPUBPath != nil {
                        Text("已导出")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.15))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                    } else {
                        Text("草稿")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 8) {
                    Text(entry.author)
                    Text("· \(entry.chapterCount) 章")
                    Text("· \(entry.totalPages) 页")
                    if entry.ocrPageCount > 0 {
                        Text("· OCR \(entry.ocrPageCount) 页")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                Text(Self.dateFormatter.string(from: entry.lastModified))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button {
                        vm.openHistoryEntry(entry)
                    } label: {
                        Label("打开", systemImage: "pencil.and.outline")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    if let epubPath = entry.lastExportedEPUBPath {
                        Button {
                            vm.revealExportedEPUB(path: epubPath)
                        } label: {
                            Label("定位 EPUB", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Spacer()

                    Button(role: .destructive) {
                        vm.deleteHistoryEntry(entry)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }
}
