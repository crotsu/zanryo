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
    private var statusItem: NSStatusItem!
    private var panelHost: NSHostingView<PanelView>!
    private var loginItem: NSMenuItem!
    private var notifyItem: NSMenuItem!
    private let notifier = LowNotifier()
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?

    // 問い合わせ（仕様書 6.5）
    /// 走査または問い合わせの最中か（同時に2つ走らせない）
    private var probing = false
    /// 前回の問い合わせを始めた時刻（成功・失敗を問わない）
    private var lastProbeStartedAt: Double?
    /// 環境変数 ZANRYO_DISABLE_PROBE=1 で問い合わせを止められる（検証用）．
    private let probeDisabled = ProcessInfo.processInfo.environment["ZANRYO_DISABLE_PROBE"] == "1"
    /// セッション記録の置き場所．更新時刻だけを見る．
    private let projectsDirectory = URL(
        fileURLWithPath: Probe.projectsDirectory(
            environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()),
        isDirectory: true)

    /// latest.json を置くディレクトリ．環境変数 ZANRYO_DATA_DIR で切り替えられる（検証用）．
    private let dataDirectory: URL = {
        if let dir = ProcessInfo.processInfo.environment["ZANRYO_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zanryo", isDirectory: true)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // ⌘ドラッグで動かした位置を macOS が記憶できるよう，名前を固定する
        statusItem.autosaveName = "zanryo"

        let menu = NSMenu()
        menu.delegate = self
        panelHost = NSHostingView(rootView: PanelView(model: model))
        let panelItem = NSMenuItem()
        panelItem.view = panelHost
        menu.addItem(panelItem)
        menu.addItem(.separator())
        loginItem = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        notifyItem = NSMenuItem(title: "残量が少ないときに通知", action: #selector(toggleNotify), keyEquivalent: "")
        notifyItem.target = self
        menu.addItem(notifyItem)
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        refresh()
        probeIfNeeded()
        requestNotificationAuthorization()
        startWatching()
        // 1分ごとに再描画し，問い合わせが要るかを判定する．メニューを開いている間も動くよう common モードに登録する．
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.probeIfNeeded()
            }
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
        statusItem.button?.attributedTitle = menuBarTitle()
        panelHost.frame.size = panelHost.fittingSize
        notifier.check(state: model.state, now: model.now)
    }

    // MARK: 問い合わせ

    /// 契機（仕様書 6.5）を満たしていれば，claude コマンドで残量を問い合わせる．
    /// セッション記録の走査とコマンドの実行はメインスレッドの外で行う．
    private func probeIfNeeded() {
        guard !probeDisabled, !probing,
              Probe.isDue(
                now: Date().timeIntervalSince1970, statuslineUpdatedAt: model.state.updatedAt,
                lastStartedAt: lastProbeStartedAt),
              let executable = Probe.claudePath(
                environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory(),
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return }
        probing = true
        Task {
            defer { probing = false }
            let directory = projectsDirectory
            let activity = await Self.background { Probe.latestSessionActivity(in: directory) }
            let now = Date().timeIntervalSince1970
            guard Probe.shouldProbe(
                now: now, latestSessionActivity: activity, statuslineUpdatedAt: model.state.updatedAt,
                lastSucceededAt: model.state.probedAt, lastStartedAt: lastProbeStartedAt)
            else { return }
            lastProbeStartedAt = now
            // 成功かどうかは，値を読み取れたかどうかで決める（終了コードは見ない）．
            // 読み取れなければ黙って無視し，今の値を維持する
            guard let output = await Self.background({ Probe.run(executable: executable) }),
                  let snapshot = Probe.parse(output)
            else { return }
            model.state.applyProbe(snapshot, at: Date().timeIntervalSince1970)
            refresh()
        }
    }

    /// 時間のかかる処理をメインスレッドの外で実行する．
    private nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }

    /// 切り替えがオンなら通知の許可を求め，結果が出たら判定し直す．
    private func requestNotificationAuthorization() {
        guard notifier.isEnabled else { return }
        notifier.requestAuthorization { [weak self] in self?.refresh() }
    }

    private func menuBarTitle() -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let title = NSMutableAttributedString()
        for segment in Display.menuBarSegments(model.state, now: model.now) {
            if title.length > 0 {
                title.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            switch segment.level {
            case .normal: break  // 色を指定せず，メニューバーの標準の色に任せる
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

    // MARK: メニュー

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        notifyItem.state = notifier.isEnabled ? .on : .off
    }

    @objc private func toggleNotify() {
        notifier.isEnabled.toggle()
        requestNotificationAuthorization()
        refresh()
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
