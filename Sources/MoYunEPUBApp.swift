import SwiftUI
import AppKit

extension Notification.Name {
    static let moYunOpenExternalFile = Notification.Name("com.moyun.epub.openExternalFile")
}

final class MoYunAppDelegate: NSObject, NSApplicationDelegate {
    static var pendingOpenURL: URL? = nil

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: {
            let ext = $0.pathExtension.lowercased()
            return ext == "pdf" || ext == "epub"
        }) else { return }
        MoYunAppDelegate.pendingOpenURL = url
        NotificationCenter.default.post(name: .moYunOpenExternalFile, object: url)
    }
}

@main
struct MoYunEPUBApp: App {
    @NSApplicationDelegateAdaptor(MoYunAppDelegate.self) var appDelegate

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("墨韵EPUB — PDF 转换与 EPUB 精排编辑器") {
            MainWorkbenchView()
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1280, height: 800)
    }
}
