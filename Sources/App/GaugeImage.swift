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
    /// 区画のまとまり（Claude Code，Codex，Antigravity）の間の隙間．区画の間より少し広くして，別のものだと分かるようにする
    static let groupGap: CGFloat = 7
    /// 区画の左右の余白
    static let padding: CGFloat = 3
    /// 枠の名前と数字の間の隙間
    static let labelGap: CGFloat = 2
    /// 角の丸み
    static let cornerRadius: CGFloat = 4
    /// 文字の大きさ
    static let fontSize: CGFloat = 10

    /// 数字が区画に入らないとき（100）に詰めてよい下限．
    static let tightest = Display.SegmentFit(padding: 1.5, labelGap: 1, kern: -0.5, scale: 1)

    static var font: NSFont { font(scale: 1) }

    private static func font(scale: CGFloat) -> NSFont {
        .monospacedDigitSystemFont(ofSize: fontSize * scale, weight: .medium)
    }

    private static var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: GaugePalette.text]
    }

    private static func rawWidth(of string: String) -> CGFloat {
        (string as NSString).size(withAttributes: attributes).width
    }

    private static func width(of string: String) -> CGFloat {
        ceil(rawWidth(of: string))
    }

    /// 区画の幅．2桁の数字が入る幅に固定し，使用率が変わっても幅が変わらないようにする．
    /// 3桁（100）のときは，区画の幅を変えずに中を詰める（`fit`）．
    static func segmentWidth(label: String) -> CGFloat {
        padding + width(of: label) + labelGap + width(of: "00") + padding
    }

    /// 区画の中での文字の詰め方．2桁までは通常の余白のまま．
    static func fit(_ segment: MenuBarSegment) -> Display.SegmentFit {
        Display.segmentFit(
            width: segmentWidth(label: segment.label),
            labelWidth: rawWidth(of: segment.label),
            valueWidth: rawWidth(of: segment.value),
            valueLength: segment.value.count,
            normal: Display.SegmentFit(padding: padding, labelGap: labelGap, kern: 0, scale: 1),
            tightest: tightest)
    }

    /// 全体の幅．
    static func totalWidth(groups: [[MenuBarSegment]]) -> CGFloat {
        Display.menuBarWidth(Display.menuBarLayout(groups, gap: gap, groupGap: groupGap) { Double(segmentWidth(label: $0)) })
    }

    /// 区画を左から並べたときの位置（並べ方は Core の `Display.menuBarLayout`）．
    private static func layout(groups: [[MenuBarSegment]]) -> [(segment: MenuBarSegment, rect: NSRect)] {
        Display.menuBarLayout(groups, gap: gap, groupGap: groupGap) { Double(segmentWidth(label: $0)) }.map {
            ($0.segment, NSRect(x: $0.x, y: 0, width: $0.width, height: height))
        }
    }

    /// 画像を作る．
    /// - Parameters:
    ///   - content: 出す区画のまとまり（Claude Code の区画，Codex の区画，Antigravity の区画．空のまとまりは詰める）と読み上げの文字列
    ///   - dark: メニューバーが暗い外観か（文字が白になる外観か）
    static func make(_ content: Display.MenuBarContent, dark: Bool) -> NSImage {
        // 出す区画が1つも無いときは，項目が消えたり押せなくなったりしないよう，ゲージの記号を1つ出す
        if content.showsMarker { return marker(accessibilityText: content.accessibilityText) }
        let groups = content.groups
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
        image.accessibilityDescription = content.accessibilityText
        return image
    }

    /// 目印（SF Symbols のゲージの記号）．大きさは Core の `Display.markerSize`．メニューバーの文字の色に合わせるテンプレート画像にする．
    static func marker(accessibilityText: String) -> NSImage {
        let side = CGFloat(Display.markerSize)
        let configuration = NSImage.SymbolConfiguration(pointSize: fontSize + 3, weight: .medium)
        let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            if let symbol {
                let size = symbol.size
                symbol.draw(in: NSRect(
                    x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                    width: size.width, height: size.height))
            } else {
                // 記号が使えない環境では，短い文字で代える
                let text = NSAttributedString(string: "残", attributes: attributes)
                let size = text.size()
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityText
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
        let fit = fit(segment)
        let label = NSAttributedString(string: segment.label, attributes: attributes)
        let value = NSMutableAttributedString(
            string: segment.value,
            attributes: [.font: font(scale: fit.scale), .foregroundColor: GaugePalette.text])
        // 字間は文字の後ろに付くので，最後の文字には付けない（右端が揃うようにする）
        if fit.kern != 0, value.length > 1 {
            value.addAttribute(.kern, value: fit.kern, range: NSRange(location: 0, length: value.length - 1))
        }
        let labelSize = label.size()
        let valueSize = value.size()
        label.draw(at: NSPoint(x: rect.minX + fit.padding, y: rect.midY - labelSize.height / 2))
        // 小さくした数字も，枠の名前と同じベースラインに置く
        let valueY = rect.midY - labelSize.height / 2 + (font(scale: fit.scale).descender - font.descender)
        value.draw(at: NSPoint(x: rect.maxX - fit.padding - valueSize.width, y: valueY))
    }
}
