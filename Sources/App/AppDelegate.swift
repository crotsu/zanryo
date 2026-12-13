import AppKit
import ServiceManagement
import SwiftUI
import ZanryoCore

/// パネルに渡す表示用の状態．
@MainActor
final class Model: ObservableObject {
    @Published var state = UsageState()
    @Published var now = Date().timeIntervalSince1970
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = Model()
    private var window: BadgeWindow!
    private let menu = NSMenu()
    private var panelHost: NSHostingView<PanelView>!
    private var loginItem: NSMenuItem!
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?

    /// latest.json を置くディレクトリ．環境変数 ZANRYO_DATA_DIR で切り替えられる（検証用）．
    private let dataDirectory: URL = {
        if let dir = ProcessInfo.processInfo.environment["ZANRYO_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zanryo", isDirectory: true)
    }()

    /// ウィンドウの位置の保存先．環境変数 ZANRYO_DEFAULTS_SUITE で切り替えられる（検証用）．
    private let defaults: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["ZANRYO_DEFAULTS_SUITE"], !suite.isEmpty,
           let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        return .standard
    }()
    private static let originKey = "windowOrigin"

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = BadgeWindow(size: BadgeView.fittingSize)
        window.badge.onClick = { [weak self] in self?.showMenu() }
        window.badge.onMoved = { [weak self] in self?.saveOrigin() }

        menu.delegate = self
        panelHost = NSHostingView(rootView: PanelView(model: model))
        let panelItem = NSMenuItem()
        panelItem.view = panelHost
        menu.addItem(panelItem)
        menu.addItem(.separator())
        loginItem = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        refresh()
        placeWindow(saved: savedOrigin())
        window.orderFrontRegardless()
        // 画面の構成が変わってウィンドウが画面の外になったら，初期位置に戻す
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.placeWindow(saved: self.window.frame.origin)
            }
        }
        startWatching()
        // 1分ごとに再描画する．メニューを開いている間も動くよう common モードに登録する．
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: 更新

    /// latest.json を読み直し，表示を更新する．
    private func refresh() {
        if let snapshot = Snapshot.load(from: dataDirectory.appendingPathComponent("latest.json")) {
            model.state.apply(snapshot)
        }
        model.now = Date().timeIntervalSince1970
        window.badge.setTitle(title())
        panelHost.frame.size = panelHost.fittingSize
    }

    private func title() -> NSAttributedString {
        let font = BadgeView.font
        let title = NSMutableAttributedString()
        for segment in Display.menuBarSegments(model.state, now: model.now) {
            if title.length > 0 {
                title.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            switch segment.level {
            case .normal: attributes[.foregroundColor] = NSColor.labelColor
            case .warning: attributes[.foregroundColor] = NSColor.systemYellow
            case .critical: attributes[.foregroundColor] = NSColor.systemRed
            }
            title.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        return title
    }

    /// ディレクトリを監視する．latest.json は mv で置き換えられるため，ファイルではなくディレクトリを見る．
    private func startWatching() {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let fd = open(dataDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }  // 監視できなくても1分ごとの読み直しで追従する
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: ウィンドウの位置

    private func savedOrigin() -> NSPoint? {
        guard let values = defaults.array(forKey: Self.originKey) as? [Double], values.count == 2 else { return nil }
        return NSPoint(x: values[0], y: values[1])
    }

    private func saveOrigin() {
        let origin = window.frame.origin
        defaults.set([Double(origin.x), Double(origin.y)], forKey: Self.originKey)
    }

    /// 位置を決める．saved が無いか画面の外なら，メイン画面の右上に置く．
    private func placeWindow(saved: NSPoint?) {
        let screens = NSScreen.screens
        guard let main = screens.first else { return }
        window.setFrameOrigin(WindowPlacement.resolveOrigin(
            saved: saved,
            windowSize: window.frame.size,
            screenFrames: screens.map(\.frame),
            mainVisibleFrame: main.visibleFrame
        ))
    }

    // MARK: メニュー

    /// 詳細パネル（メニュー）をウィンドウのすぐ下に開く．
    private func showMenu() {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: window.badge)
    }

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "ログイン時の起動を切り替えられませんでした"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
