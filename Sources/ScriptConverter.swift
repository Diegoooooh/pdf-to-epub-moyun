import Foundation

/// 100% 本地离线繁简转换工具，基于 macOS 原生 CoreFoundation ICU 转换表
enum ScriptConverter {
    static func convert(_ text: String, mode: ScriptConversion) -> String {
        guard !text.isEmpty else { return text }
        switch mode {
        case .preserve:
            return text
        case .toSimplified:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Hant-Hans" as CFString, false)
            return mutable as String
        case .toTraditional:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
            return mutable as String
        }
    }
}
