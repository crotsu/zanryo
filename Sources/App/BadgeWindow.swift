import AppKit
import ZanryoCore

/// デスクトップに常時表示する小さなウィンドウ（枠なし，常に手前，フォーカスを奪わない）．
@MainActor
final class BadgeWindow: NSPanel {
    let badge: BadgeView

    init(size: NSSize) {
        badge = BadgeView(frame: NSRect(origin: .zero, size: size))
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .vibrantDark)  // 背景が暗い半透明なので，文字は明るい色にする
        contentView = badge
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// ウィンドウの中身．半透明で角丸の背景に文字列を出し，クリックとドラッグを区別する．
@MainActor
final class BadgeView: NSView {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let padding = NSSize(width: 10, height: 5)

    /// クリック（左，またはドラッグを伴わない押下）と右クリックで呼ぶ
    var onClick: (() -> Void)?
    /// ドラッグで移動し終えたときに呼ぶ
    var onMoved: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var mouseDownLocation = NSPoint.zero
    private var originAtMouseDown = NSPoint.zero
    private var isDragging = false

    /// 最も幅の広い文字列が収まる大きさ．表示が変わってもウィンドウの大きさは変えない．
    static var fittingSize: NSSize {
        let widest = NSAttributedString(string: "5h 100% 週 100%", attributes: [.font: font])
        let text = widest.size()
        return NSSize(width: ceil(text.width) + padding.width * 2, height: ceil(text.height) + padding.height * 2)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let background = NSVisualEffectView(frame: bounds)
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.masksToBounds = true
        background.autoresizingMask = [.width, .height]
        addSubview(background)

        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ title: NSAttributedString) {
        label.attributedStringValue = title
    }

    // マウスの操作はすべてこのビューで受ける
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = NSEvent.mouseLocation
        originAtMouseDown = window?.frame.origin ?? .zero
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - mouseDownLocation.x
        let dy = now.y - mouseDownLocation.y
        if !isDragging && !WindowPlacement.isDrag(dx: dx, dy: dy) { return }
        isDragging = true
        window?.setFrameOrigin(NSPoint(x: originAtMouseDown.x + dx, y: originAtMouseDown.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            onMoved?()
        } else {
            onClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?()
    }
}
