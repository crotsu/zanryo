import AppKit
import ZanryoCore

/// 使用率バーの色（メニューバーとパネルで共通）．
enum GaugePalette {
    /// バーの色．明るい外観と暗い外観のそれぞれに合う色を macOS が選ぶ．
    static func fill(_ color: GaugeColor) -> NSColor {
        switch color {
        case .green: .systemGreen
        case .yellow: .systemYellow
        case .red: .systemRed
        }
    }

    /// メニューバーの区画の下地．
    /// 暗いメニューバーでは，黒い文字が読める明るさの灰色にする．
    static func track(dark: Bool) -> NSColor {
        dark ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0, alpha: 0.13)
    }

    /// メニューバーの文字の色（固定）．
    /// バーの色（緑・黄・赤）はどちらの外観でも明るいので，文字は常に黒にする．
    static var text: NSColor { NSColor(white: 0, alpha: 0.9) }
}

/// メニューバーに出す画像（文字の後ろに使用率バーを描いたもの）．
enum GaugeImage {
    /// 区画の高さ
    static let height: CGFloat = 16
    /// 区画の間の隙間
    static let gap: CGFloat = 3
    /// 区画のまとまり（Claude Code と Codex）の間の隙間．区画の間より少し広くして，別のものだと分かるようにする
    static let groupGap: CGFloat = 7
    /// 区画の左右の余白
    static let padding: CGFloat = 3
    /// 枠の名前と数字の間の最小の隙間
    static let labelGap: CGFloat = 2
    /// 角の丸み
    static let cornerRadius: CGFloat = 4

    static var font: NSFont { .monospacedDigitSystemFont(ofSize: 11, weight: .medium) }

    private static var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: GaugePalette.text]
    }

    private static func width(of string: String) -> CGFloat {
        ceil((string as NSString).size(withAttributes: attributes).width)
    }

    /// 区画の幅．数字が最も広い「100%」のときの幅に固定し，使用率が変わっても幅が変わらないようにする．
    static func segmentWidth(label: String) -> CGFloat {
        padding + width(of: label) + labelGap + width(of: "100%") + padding
    }

    /// 全体の幅．
    static func totalWidth(groups: [[MenuBarSegment]]) -> CGFloat {
        layout(groups: groups).last.map { $0.rect.maxX } ?? 0
    }

    /// 区画を左から並べたときの位置．まとまりの中は `gap`，まとまりの間は `groupGap` を空ける．
    private static func layout(groups: [[MenuBarSegment]]) -> [(segment: MenuBarSegment, rect: NSRect)] {
        var result: [(segment: MenuBarSegment, rect: NSRect)] = []
        var x: CGFloat = 0
        for group in groups where !group.isEmpty {
            if !result.isEmpty { x += groupGap - gap }
            for segment in group {
                let width = segmentWidth(label: segment.label)
                result.append((segment, NSRect(x: x, y: 0, width: width, height: height)))
                x += width + gap
            }
        }
        return result
    }

    /// 画像を作る．
    /// - Parameters:
    ///   - groups: 区画のまとまり（Claude Code の区画，Codex の区画）．空のまとまりは詰める
    ///   - dark: メニューバーが暗い外観か（文字が白になる外観か）
    static func make(groups: [[MenuBarSegment]], dark: Bool) -> NSImage {
        let items = layout(groups: groups)
        let total = totalWidth(groups: groups)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let image = NSImage(size: NSSize(width: total, height: height), flipped: false) { _ in
            let draw = {
                for item in items {
                    drawSegment(item.segment, in: item.rect, dark: dark)
                }
            }
            // システムの色（緑・黄・赤）を，指定した外観の色として解決する
            if let appearance {
                appearance.performAsCurrentDrawingAppearance(draw)
            } else {
                draw()
            }
            return true
        }
        // 色をそのまま出す（テンプレート画像にすると単色になる）
        image.isTemplate = false
        image.accessibilityDescription = items.map(\.segment.text).joined(separator: " ")
        return image
    }

    private static func drawSegment(_ segment: MenuBarSegment, in rect: NSRect, dark: Bool) {
        NSGraphicsContext.saveGraphicsState()
        // 下地とバーを同じ角丸で切り抜く
        NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        GaugePalette.track(dark: dark).setFill()
        rect.fill()
        if let color = segment.color {
            let fillWidth = Display.gaugeFillWidth(used: segment.used, width: rect.width)
            if fillWidth > 0 {
                GaugePalette.fill(color).setFill()
                NSRect(x: rect.minX, y: rect.minY, width: fillWidth, height: rect.height).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        // 文字はバーの上に重ねる．枠の名前は左寄せ，数字は右寄せ（桁が変わっても位置が揺れない）
        let label = NSAttributedString(string: segment.label, attributes: attributes)
        let value = NSAttributedString(string: segment.value, attributes: attributes)
        let labelSize = label.size()
        let valueSize = value.size()
        label.draw(at: NSPoint(x: rect.minX + padding, y: rect.midY - labelSize.height / 2))
        value.draw(at: NSPoint(x: rect.maxX - padding - valueSize.width, y: rect.midY - valueSize.height / 2))
    }
}
