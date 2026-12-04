import SwiftUI

struct GeminiSettingsSheetView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var activeTab: Int = 0 // 0 = OCR 接口（百度 PaddleOCR / 视觉大模型）, 1 = 文本精排 AI
    @State private var revealKey: Bool = false
    @State private var revealPaddleToken: Bool = false
    @State private var revealVisionKey: Bool = false

    @State private var isTesting: Bool = false
    @State private var isFetchingModels: Bool = false
    @State private var liveModels: [String] = []
    @State private var testStatusMessage: String? = nil
    @State private var testSucceeded: Bool = false

    private static let visionQuickPresets: [(label: String, provider: AIProvider, baseURL: String, model: String)] = [
        ("硅基流动 · Qwen2.5-VL", .openaiCompatible, "https://api.siliconflow.cn/v1", "Qwen/Qwen2.5-VL-72B-Instruct"),
        ("Google Gemini Flash", .gemini, AIProvider.gemini.defaultBaseURL, "gemini-3.8-flash"),
        ("OpenAI GPT-4o-mini", .openaiCompatible, "https://api.openai.com/v1", "gpt-4o-mini")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("API 设置", systemImage: "key.fill")
                    .font(.headline)
                Spacer()
                Picker("", selection: $activeTab) {
                    Text("OCR 接口（PaddleOCR）").tag(0)
                    Text("文本精排 AI").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
                Spacer()
                Button("保存并关闭") {
                    vm.geminiConfig.save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if activeTab == 0 {
                ocrAPIForm
            } else {
                textModelForm
            }
        }
        .frame(width: 680, height: 550)
        .onAppear {
            activeTab = vm.preferredAPISettingsTab
        }
        .onChange(of: activeTab) { _, _ in
            liveModels = []
            testStatusMessage = nil
        }
        .onDisappear {
            vm.geminiConfig.save()
        }
    }

    // MARK: - Tab 0: OCR API (Default: Baidu AI Studio PaddleOCR)

    private var ocrAPIForm: some View {
        Form {
            Section("OCR 引擎选择") {
                Picker("接口类型", selection: $vm.geminiConfig.ocrServiceType) {
                    ForEach(OCRServiceType.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .onChange(of: vm.geminiConfig.ocrServiceType) { _, _ in
                    testStatusMessage = nil
                    liveModels = []
                }
            }

            if vm.geminiConfig.ocrServiceType == .baiduPaddleOCR {
                baiduPaddleFormSections
            } else {
                visionLLMFormSections
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var baiduPaddleFormSections: some View {
        Section("百度 AI Studio 访问令牌与接口") {
            HStack(spacing: 8) {
                if revealPaddleToken {
                    TextField("粘贴 AI Studio 访问令牌 (TOKEN)", text: $vm.geminiConfig.paddleToken)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                } else {
                    SecureField("粘贴 AI Studio 访问令牌 (TOKEN)", text: $vm.geminiConfig.paddleToken)
                        .textFieldStyle(.roundedBorder)
                }
                Button {
                    revealPaddleToken.toggle()
                } label: {
                    Image(systemName: revealPaddleToken ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)

                if !vm.geminiConfig.paddleToken.isEmpty {
                    Button("清空") {
                        vm.geminiConfig.paddleToken = ""
                        testStatusMessage = nil
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Text("Job URL")
                    .frame(width: 62, alignment: .leading)
                TextField(PaddleOCRService.defaultJobURL, text: $vm.geminiConfig.paddleJobURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                Button("默认") {
                    vm.geminiConfig.paddleJobURL = PaddleOCRService.defaultJobURL
                }
                .controlSize(.small)
            }

            Toggle("强制直连（忽略系统代理）", isOn: $vm.geminiConfig.paddleBypassSystemProxy)
                .font(.caption)
        }

        Section("解析模型与自动分段") {
            HStack(spacing: 8) {
                Text("模型名")
                    .frame(width: 62, alignment: .leading)
                TextField("PaddleOCR-VL-1.6", text: $vm.geminiConfig.paddleModel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))

                Button {
                    fetchPaddleModels()
                } label: {
                    if isFetchingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("拉取列表", systemImage: "arrow.clockwise")
                    }
                }
                .controlSize(.small)
                .disabled(isFetchingModels)
            }

            if !liveModels.isEmpty {
                Picker("可用模型", selection: $vm.geminiConfig.paddleModel) {
                    ForEach(liveModels, id: \.self) { m in Text(m).tag(m) }
                }
            } else {
                HStack(spacing: 6) {
                    Text("模型快选：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(PaddleOCRService.presetModels, id: \.id) { preset in
                        let selected = vm.geminiConfig.paddleModel == preset.id
                        Button(preset.label) {
                            vm.geminiConfig.paddleModel = preset.id
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? .accentColor : .secondary)
                        .controlSize(.mini)
                    }
                }
            }

            Picker("每段切分页数", selection: $vm.geminiConfig.paddlePagesPerChunk) {
                Text("5 页 / 段（最快出结果）").tag(5)
                Text("10 页 / 段（推荐）").tag(10)
                Text("15 页 / 段").tag(15)
                Text("20 页 / 段").tag(20)
                Text("50 页 / 段").tag(50)
            }

            Picker("云端并发作业数", selection: $vm.geminiConfig.paddleJobConcurrency) {
                Text("1 路（推荐，防 500）").tag(1)
                Text("2 路").tag(2)
                Text("3 路").tag(3)
            }

            HStack(spacing: 10) {
                Button {
                    runPaddleConnectionTest()
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("测试令牌与连接（0 额度消耗）", systemImage: "network")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting || !vm.geminiConfig.hasPaddleToken)

                if let msg = testStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(testSucceeded ? .green : .red)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private var visionLLMFormSections: some View {
        Section("AI 视觉大模型（备选）") {
            Picker("接口协议", selection: Binding(
                get: { vm.geminiConfig.visionProvider },
                set: { newProvider in
                    vm.geminiConfig.switchVisionProvider(to: newProvider)
                    liveModels = []
                    testStatusMessage = nil
                }
            )) {
                Text("OpenAI 兼容（硅基流动 / Qwen-VL / GPT-4o）").tag(AIProvider.openaiCompatible)
                Text("Google Gemini").tag(AIProvider.gemini)
            }

            HStack(spacing: 6) {
                Text("快填：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Self.visionQuickPresets, id: \.label) { p in
                    Button(p.label) {
                        vm.geminiConfig.visionProvider = p.provider
                        vm.geminiConfig.visionBaseURL = p.baseURL
                        vm.geminiConfig.visionModelName = p.model
                        liveModels = []
                        testStatusMessage = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            HStack(spacing: 8) {
                if revealVisionKey {
                    TextField("输入视觉模型 API Key", text: $vm.geminiConfig.visionAPIKey)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("输入视觉模型 API Key", text: $vm.geminiConfig.visionAPIKey)
                        .textFieldStyle(.roundedBorder)
                }
                Button {
                    revealVisionKey.toggle()
                } label: {
                    Image(systemName: revealVisionKey ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }

            TextField("Base URL", text: $vm.geminiConfig.visionBaseURL)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))

            HStack(spacing: 8) {
                TextField("模型 ID", text: $vm.geminiConfig.visionModelName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                Button {
                    fetchLiveModels(forVision: true)
                } label: {
                    if isFetchingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("拉取列表", systemImage: "arrow.clockwise")
                    }
                }
                .controlSize(.small)
                .disabled(isFetchingModels || !vm.geminiConfig.hasVisionKey)
            }

            if !liveModels.isEmpty {
                Picker("可用模型", selection: $vm.geminiConfig.visionModelName) {
                    ForEach(liveModels, id: \.self) { m in Text(m).tag(m) }
                }
            }

            Toggle("强制直连（忽略系统代理）", isOn: $vm.geminiConfig.visionBypassSystemProxy)
                .font(.caption)

            HStack(spacing: 10) {
                Button {
                    runConnectionTest(forVision: true)
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("测试视觉接口连接", systemImage: "network")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTesting || !vm.geminiConfig.hasVisionKey)

                if let msg = testStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(testSucceeded ? .green : .red)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
            }
        }
    }

    // MARK: - Tab 1: Text Polish AI Model

    private var textModelForm: some View {
        Form {
            Section("文本精排接口（分章 / 楷体 / 弹窗脚注）") {
                Picker("服务商", selection: Binding(
                    get: { vm.geminiConfig.provider },
                    set: { newProvider in
                        vm.geminiConfig.switchProvider(to: newProvider)
                        liveModels = []
                        testStatusMessage = nil
                    }
                )) {
                    ForEach(AIProvider.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }

                HStack(spacing: 8) {
                    if revealKey {
                        TextField(vm.geminiConfig.provider.keyPlaceholder, text: $vm.geminiConfig.apiKey)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        SecureField(vm.geminiConfig.provider.keyPlaceholder, text: $vm.geminiConfig.apiKey)
                            .textFieldStyle(.roundedBorder)
                    }
                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)

                    if !vm.geminiConfig.apiKey.isEmpty {
                        Button("清空") {
                            vm.geminiConfig.apiKey = ""
                            liveModels = []
                            testStatusMessage = nil
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    TextField("Base URL", text: $vm.geminiConfig.baseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Button("恢复默认") {
                        vm.geminiConfig.baseURL = vm.geminiConfig.provider.defaultBaseURL
                    }
                    .controlSize(.small)
                }

                Toggle("强制直连（忽略系统代理）", isOn: $vm.geminiConfig.bypassSystemProxy)
                    .font(.caption)

                Picker("精排并发数", selection: $vm.geminiConfig.concurrencyLimit) {
                    Text("1 路").tag(1)
                    Text("2 路").tag(2)
                    Text("3 路（推荐）").tag(3)
                    Text("4 路").tag(4)
                    Text("5 路").tag(5)
                }

                Picker("Token 策略", selection: $vm.geminiConfig.textPolishTokenMode) {
                    ForEach(TextPolishTokenMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
            }

            Section("文本模型") {
                HStack(spacing: 8) {
                    Text("模型 ID")
                        .frame(width: 60, alignment: .leading)
                    TextField("例如 deepseek-chat", text: $vm.geminiConfig.modelName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    Button {
                        fetchLiveModels(forVision: false)
                    } label: {
                        if isFetchingModels {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("拉取列表", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isFetchingModels || !vm.geminiConfig.hasTextKey)
                }

                if !liveModels.isEmpty {
                    Picker("可用模型", selection: $vm.geminiConfig.modelName) {
                        ForEach(liveModels, id: \.self) { m in Text(m).tag(m) }
                    }
                } else {
                    HStack(spacing: 6) {
                        Text("快选：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(vm.geminiConfig.provider.presetModels, id: \.id) { preset in
                            Button(preset.id) {
                                vm.geminiConfig.modelName = preset.id
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        runConnectionTest(forVision: false)
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("测试文本接口连接", systemImage: "network")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isTesting || !vm.geminiConfig.hasTextKey)

                    if let msg = testStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(testSucceeded ? .green : .red)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                }
            }

            Section("精修项") {
                Toggle("自动分目录", isOn: $vm.geminiConfig.enableAutoTOCSplitting)
                Toggle("OCR 纠错与断行合并", isOn: $vm.geminiConfig.enableOCRCorrection)
                Toggle("提取 Kindle 弹窗脚注", isOn: $vm.geminiConfig.enableFootnoteExtraction)
                Toggle("识别楷体引文与书信", isOn: $vm.geminiConfig.enableKaitiDetection)
                Toggle("清除页眉页脚与水印", isOn: $vm.geminiConfig.enableClutterRemoval)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Actions

    private func fetchPaddleModels() {
        vm.geminiConfig.save()
        let cfg = vm.geminiConfig
        isFetchingModels = true
        testStatusMessage = "正在从百度官方文档与远程清单拉取最新模型..."
        testSucceeded = false
        Task {
            let result = await PaddleOCRService.fetchAvailableModels(config: cfg)
            await MainActor.run {
                isFetchingModels = false
                liveModels = result.models
                testSucceeded = true
                testStatusMessage = result.sourceSummary
            }
        }
    }

    private func runPaddleConnectionTest() {
        vm.geminiConfig.save()
        let cfg = vm.geminiConfig
        isTesting = true
        testStatusMessage = "正在校验 AI Studio 访问令牌..."
        testSucceeded = false
        Task {
            do {
                let result = try await PaddleOCRService.testConnection(config: cfg)
                await MainActor.run {
                    isTesting = false
                    testSucceeded = true
                    testStatusMessage = result
                }
            } catch {
                await MainActor.run {
                    isTesting = false
                    testSucceeded = false
                    testStatusMessage = error.localizedDescription
                }
            }
        }
    }

    private func fetchLiveModels(forVision: Bool) {
        vm.geminiConfig.save()
        let targetCfg = forVision ? vm.geminiConfig.buildVisionAPIConfig() : vm.geminiConfig
        isFetchingModels = true
        testStatusMessage = "正在拉取模型列表..."
        testSucceeded = false
        Task {
            do {
                let models = try await GeminiAIService.fetchAvailableModels(config: targetCfg)
                await MainActor.run {
                    isFetchingModels = false
                    if models.isEmpty {
                        testSucceeded = false
                        testStatusMessage = "未拉取到可用模型。"
                    } else {
                        liveModels = models
                        testSucceeded = true
                        testStatusMessage = "已拉取 \(models.count) 个模型。"
                    }
                }
            } catch {
                await MainActor.run {
                    isFetchingModels = false
                    testSucceeded = false
                    testStatusMessage = error.localizedDescription
                }
            }
        }
    }

    private func runConnectionTest(forVision: Bool) {
        vm.geminiConfig.save()
        let targetCfg = forVision ? vm.geminiConfig.buildVisionAPIConfig() : vm.geminiConfig
        isTesting = true
        testStatusMessage = "正在测试连接..."
        testSucceeded = false
        Task {
            do {
                let result = try await GeminiAIService.testConnection(config: targetCfg)
                await MainActor.run {
                    isTesting = false
                    testSucceeded = true
                    testStatusMessage = result
                }
            } catch {
                await MainActor.run {
                    isTesting = false
                    testSucceeded = false
                    testStatusMessage = error.localizedDescription
                }
            }
        }
    }
}
