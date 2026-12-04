import SwiftUI
import WebKit

struct KindleWebView: NSViewRepresentable {
    let html: String
    let chapterID: UUID?

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coord = context.coordinator
        let chapterChanged = (coord.lastChapterID != chapterID)
        guard coord.lastHTML != html || chapterChanged else { return }

        coord.lastHTML = html
        coord.lastChapterID = chapterID
        coord.loadGeneration += 1
        let gen = coord.loadGeneration

        if chapterChanged || !coord.hasLoadedOnce {
            coord.savedScrollX = 0
            coord.savedScrollY = 0
            coord.pendingRestoreScroll = false
            coord.hasLoadedOnce = true
            webView.loadHTMLString(html, baseURL: URL(fileURLWithPath: "/"))
            return
        }

        // Same chapter edited: capture current scroll position before reloading HTML
        let js = "[window.scrollX || document.documentElement.scrollLeft || 0, window.scrollY || document.documentElement.scrollTop || 0]"
        webView.evaluateJavaScript(js) { result, _ in
            guard coord.loadGeneration == gen else { return }
            if let arr = result as? [NSNumber], arr.count >= 2 {
                let x = arr[0].doubleValue
                let y = arr[1].doubleValue
                if !coord.pendingRestoreScroll || x != 0 || y != 0 {
                    coord.savedScrollX = x
                    coord.savedScrollY = y
                }
            }
            coord.pendingRestoreScroll = true
            webView.loadHTMLString(coord.lastHTML, baseURL: URL(fileURLWithPath: "/"))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""
        var lastChapterID: UUID? = nil
        var hasLoadedOnce: Bool = false
        var loadGeneration: Int = 0
        var savedScrollX: Double = 0
        var savedScrollY: Double = 0
        var pendingRestoreScroll: Bool = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard pendingRestoreScroll else { return }
            let x = savedScrollX
            let y = savedScrollY
            pendingRestoreScroll = false
            let restoreJS = "window.scrollTo(\(x), \(y)); requestAnimationFrame(function(){ window.scrollTo(\(x), \(y)); });"
            webView.evaluateJavaScript(restoreJS, completionHandler: nil)
        }
    }
}

struct RightKindlePreviewView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Preview Controls Header
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "ipad.landscape")
                        .foregroundStyle(.secondary)
                    Text("Kindle 实时仿真预览")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()

                    // Font size stepper
                    HStack(spacing: 2) {
                        Button("A-") { vm.previewFontSize = max(12, vm.previewFontSize - 1) }
                        Text("\(vm.previewFontSize)")
                            .font(.caption2)
                            .frame(width: 22)
                        Button("A+") { vm.previewFontSize = min(24, vm.previewFontSize + 1) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                if vm.project != nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Picker("", selection: Binding(
                                get: { vm.project?.settings.theme ?? .academic },
                                set: { vm.project?.settings.theme = $0 }
                            )) {
                                ForEach(BookTheme.allCases) { t in
                                    Text(t.rawValue).tag(t)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(minWidth: 84)

                            Picker("", selection: Binding(
                                get: { vm.project?.settings.writingMode ?? .horizontal },
                                set: { vm.project?.settings.writingMode = $0 }
                            )) {
                                Text("横排").tag(WritingMode.horizontal)
                                Text("竖排").tag(WritingMode.verticalRTL)
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 66)

                            Picker("", selection: Binding(
                                get: { vm.project?.settings.scriptConversion ?? .preserve },
                                set: { vm.project?.settings.scriptConversion = $0 }
                            )) {
                                Text("原字").tag(ScriptConversion.preserve)
                                Text("繁→简").tag(ScriptConversion.toSimplified)
                                Text("简→繁").tag(ScriptConversion.toTraditional)
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 72)

                            Picker("", selection: $vm.previewTone) {
                                ForEach(KindlePreviewTone.allCases) { tone in
                                    Text(tone.rawValue).tag(tone)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 62)
                        }
                    }
                }
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Kindle Device Frame
            ZStack {
                Color(nsColor: .windowBackgroundColor)

                VStack(spacing: 0) {
                    // Simulated Kindle Status Bar
                    HStack {
                        Text(vm.project?.title ?? "墨韵EPUB")
                            .lineLimit(1)
                        Spacer()
                        Text(vm.project?.settings.writingMode == .verticalRTL ? "竖排 RTL" : "Kindle EPUB 3")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(vm.previewTone == .night ? Color.gray : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(screenBackgroundColor)

                    Divider().opacity(0.35)

                    // Live WKWebView
                    KindleWebView(html: vm.previewHTML, chapterID: vm.selectedChapterID)
                        .background(screenBackgroundColor)

                    Divider().opacity(0.35)

                    // Simulated Kindle Footer
                    HStack {
                        Text("点击上标 [1] 可预览弹窗脚注")
                        Spacer()
                        Text(previewFontFooterLabel)
                            .lineLimit(1)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(vm.previewTone == .night ? Color.gray : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(screenBackgroundColor)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.black.opacity(0.78), lineWidth: 8)
                )
                .padding(4)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                .padding(14)
            }
        }
        .frame(minWidth: 340, idealWidth: 410, maxWidth: 520)
    }

    private var previewFontFooterLabel: String {
        guard let settings = vm.project?.settings else { return "思源宋体 + 霞鹜文楷" }
        var parts: [String] = []
        if settings.embedBodyFont {
            let name = FontEmbedManager.resolveBodyFont(settings: settings)?.displayName ?? "思源宋体"
            parts.append(name.replacingOccurrences(of: "（内置）", with: ""))
        }
        if settings.embedKaitiFont {
            let name = FontEmbedManager.resolveKaitiFont(settings: settings)?.displayName ?? "霞鹜文楷"
            let short = name.replacingOccurrences(of: "（内置）", with: "")
            parts.append(settings.lockKaitiFont ? "\(short)·锁定" : short)
        }
        return parts.isEmpty ? "系统字体栈" : parts.joined(separator: " + ")
    }

    private var screenBackgroundColor: Color {
        switch vm.previewTone {
        case .paper: return Color(red: 0.98, green: 0.976, blue: 0.96)
        case .sepia: return Color(red: 0.957, green: 0.925, blue: 0.847)
        case .night: return Color(red: 0.10, green: 0.105, blue: 0.12)
        }
    }
}
