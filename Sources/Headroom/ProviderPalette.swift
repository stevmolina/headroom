import AppKit
import SwiftUI

/// One vivid color per provider, with light and dark variants tuned for the
/// translucent glass panel. Keys match `ProviderLogos.key(for:)`, plus model ids.
enum ProviderPalette {
    private struct Pair { var light: UInt32; var dark: UInt32 }

    private static let pairs: [String: Pair] = [
        "claude": Pair(light: 0xD4552B, dark: 0xFF8A5B),       // Claude orange
        "codex": Pair(light: 0x0E9F7E, dark: 0x1FD6A8),        // OpenAI teal-green
        "antigravity": Pair(light: 0x7A4FE0, dark: 0xAB8BFF),  // Gemini violet
        "grok": Pair(light: 0x0A93B8, dark: 0x2FD0EC),         // cyan
        "cursor": Pair(light: 0xCC2F9A, dark: 0xFF62CF),       // magenta
        "copilot": Pair(light: 0x4E54E0, dark: 0x8D92FF),      // indigo
        "muse": Pair(light: 0x1F6FEB, dark: 0x4D9BFF),         // Meta blue
        "opencode": Pair(light: 0x2F9E44, dark: 0x51CF66),     // OpenCode emerald
        "other": Pair(light: 0x5C7190, dark: 0x93A6C2),        // slate
        "accent": Pair(light: 0x3F5CF2, dark: 0x6F8BFF),       // week bars
    ]

    /// Provider key for a provider name, client id or model id.
    static func key(for name: String) -> String {
        if let k = ProviderLogos.key(for: name) { return k }
        let p = name.lowercased()
        if p.contains("muse") || p.contains("meta") { return "muse" }
        if ["glm", "kimi", "minimax", "deepseek"].contains(where: p.contains) { return "opencode" }
        if ["opus", "sonnet", "haiku", "fable"].contains(where: p.contains) { return "claude" }
        if p.contains("gpt") || p.contains("codex") || p.contains("davinci")
            || ["o1", "o3", "o4"].contains(where: { p.hasPrefix($0) || p.contains("/\($0)") || p.contains("-\($0)") }) {
            return "codex"
        }
        return "other"
    }

    /// The provider color. `step` lightens it for a second or third model of the same provider.
    static func color(for name: String, step: Int = 0) -> Color {
        color(key: key(for: name), step: step)
    }

    static func color(key: String, step: Int = 0) -> Color {
        let pair = pairs[key] ?? pairs["other"]!
        let amount = min(0.55, 0.24 * Double(step))
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let base = nsColor(dark ? pair.dark : pair.light)
            guard amount > 0 else { return base }
            // Lighter on dark glass, a touch lighter on light glass: still distinct, still the same hue.
            return base.blended(withFraction: amount, of: .white) ?? base
        })
    }

    /// The single accent for non-provider charts (last 7 days).
    static var accent: Color { color(key: "accent") }

    private static func nsColor(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Theme {
    /// Ring arc color: the provider's color when healthy, amber or red when not.
    static func ring(for level: Level, provider: String?) -> Color {
        switch level {
        case .normal: return provider.map { ProviderPalette.color(for: $0) } ?? ok
        case .low: return amber
        case .critical: return red
        }
    }
}
