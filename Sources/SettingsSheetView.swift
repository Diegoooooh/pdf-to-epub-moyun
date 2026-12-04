import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("排版与解析设置", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if vm.project != nil {
                Form {
                    Section("版式") {
                        Picker("主题", selection: settingBinding(\.theme)) {
                            ForEach(BookTheme.allCases) { theme in
                                Text(theme.rawValue).tag(theme)
                            }
                        }

                        Picker("方向", selection: settingBinding(\.writingMode)) {
                            Text("现代横排").tag(WritingMode.horizontal)
                            Text("传统竖排").tag(WritingMode.verticalRTL)
                        }

                        Picker("繁简转换", selection: settingBinding(\.scriptConversion)) {
                            ForEach(ScriptConversion.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }

                        Toggle("正文首行缩进 2 字符", isOn: settingBinding(\.indentFirstLine))

                        HStack {
                            Text("行高 \(String(format: "%.2f", vm.project?.settings.lineHeight ?? 1.75))")
                            Slider(value: settingBinding(\.lineHeight), in: 1.35...2.2, step: 0.05)
                        }

                        HStack {
                            Text("段距 \(String(format: "%.2f", vm.project?.settings.paragraphSpacing ?? 0.55)) em")
                            Slider(value: settingBinding(\.paragraphSpacing), in: 0.0...1.4, step: 0.05)
                        }
                    }

                    Section("嵌入字体与楷体锁定") {
                        HStack {
                            Image(systemName: "textformat")
                                .foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("正文字体")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(vm.project.flatMap { FontEmbedManager.resolveBodyFont(settings: $0.settings)?.displayName } ?? "思源宋体（内置）")
                                    .font(.callout)
                            }
                            Spacer()
                            if vm.project?.settings.customBodyFontPath != nil {
                                Button("恢复内置") {
                                    vm.resetCustomBodyFont()
                                }
                                .controlSize(.small)
                            }
                            Button("替换字体...") {
                                vm.pickCustomBodyFont()
                            }
                            .controlSize(.small)
                        }

                        HStack {
                            Image(systemName: "pencil.and.outline")
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("楷体字体（引文与书信）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(vm.project.flatMap { FontEmbedManager.resolveKaitiFont(settings: $0.settings)?.displayName } ?? "霞鹜文楷（内置）")
                                    .font(.callout)
                                Text("可替换为本机的楷体_GB2312、方正楷体等 .ttf / .otf 字体")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if vm.project?.settings.customKaitiFontPath != nil {
                                Button("恢复内置") {
                                    vm.resetCustomKaitiFont()
                                }
                                .controlSize(.small)
                            }
                            Button("替换字体...") {
                                vm.pickCustomKaitiFont()
                            }
                            .controlSize(.small)
                        }

                        Toggle("嵌入正文与楷体字体（手机 / 微信读书与 Mac 预览一致）", isOn: Binding(
                            get: { (vm.project?.settings.embedBodyFont ?? true) && (vm.project?.settings.embedKaitiFont ?? true) },
                            set: { newVal in
                                guard vm.project != nil else { return }
                                vm.recordUndoSnapshot(actionName: newVal ? "开启嵌入正文与楷体" : "关闭嵌入字体")
                                vm.project?.settings.embedBodyFont = newVal
                                vm.project?.settings.embedKaitiFont = newVal
                                vm.project?.settings.kaitiStyleMode = newVal ? .embeddedFont : .systemStack
                            }
                        ))

                        Toggle("锁定「楷体引文」与「楷体书信」（阅读器换字时不覆盖楷体）", isOn: settingBinding(\.lockKaitiFont))

                        Toggle("导出时按本书汉字智能裁剪字体子集（仅增约 1–3 MB）", isOn: settingBinding(\.subsetEmbeddedFonts))

                        Toggle("书信淡雅边框", isOn: settingBinding(\.kaitiLetterFrame))
                    }

                    Section("Kindle 导出") {
                        Toggle("原生弹窗脚注（EPUB 3）", isOn: settingBinding(\.kindlePopupFootnotes))
                        Toggle("压缩插图（适配 Send to Kindle）", isOn: settingBinding(\.compressImagesForSendToKindle))
                        if vm.project?.settings.compressImagesForSendToKindle == true {
                            Picker("插图最大宽度", selection: settingBinding(\.maxImageWidth)) {
                                Text("900 px").tag(900)
                                Text("1200 px（推荐）").tag(1200)
                                Text("1600 px").tag(1600)
                            }
                        }
                    }

                    Section("PDF 解析") {
                        Toggle("剔除页眉页脚与页码", isOn: settingBinding(\.removeHeadersFooters))
                        Toggle("双栏自动重排", isOn: settingBinding(\.detectTwoColumn))
                        Toggle("自动识别楷体引文", isOn: settingBinding(\.autoDetectKaitiQuotes))
                        Toggle("自动提取并插入插图", isOn: settingBinding(\.extractImages))
                        Toggle("强制全部页面离线 OCR", isOn: settingBinding(\.forceOCR))
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 600, height: 590)
    }

    private func settingBinding<T: Equatable>(_ keyPath: WritableKeyPath<TypesettingSettings, T>) -> Binding<T> {
        let fallback = TypesettingSettings()[keyPath: keyPath]
        return Binding(
            get: { vm.project?.settings[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard vm.project != nil else { return }
                if vm.project?.settings[keyPath: keyPath] != newValue {
                    vm.recordUndoSnapshot(actionName: "调整排版设置")
                    vm.project?.settings[keyPath: keyPath] = newValue
                }
            }
        )
    }
}
