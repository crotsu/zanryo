import AppKit
import ServiceManagement
import SwiftUI
import ZanryoCore

/// パネルに渡す表示用の状態．
@MainActor
final class Model: ObservableObject {
    @Published var status = "利用枠を取得中…"
    @Published var codex: CodexState?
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
    private var timer: Timer?
    private var appearanceObservation: NSKeyValueObservation?

    // Codex の利用枠の取得
    /// 走査または取得の最中か（同時に2つ走らせない）
    private var codexFetching = false
    /// 前回の取得を始めた時刻（成功・失敗を問わない）
    private var lastCodexStartedAt: Double?
    /// 環境変数 ZANRYO_DISABLE_CODEX=1 で Codex の取得と表示を止められる（検証用）．
    private let codexDisabled = Codex.isDisabled(environment: ProcessInfo.processInfo.environment)
    /// Codex のセッション記録の置き場所．更新時刻だけを見る．
    private let codexSessionsDirectory = URL(
        fileURLWithPath: Codex.sessionsDirectory(
            environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()),
        isDirectory: true)

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // ⌘ドラッグで動かした位置を macOS が記憶できるよう，名前を固定する
        statusItem.autosaveName = "zanryo"
        statusItem.button?.imagePosition = .imageOnly
        // メニューバーの外観（ライト／ダーク，壁紙による明暗）が変わったら描き直す
        appearanceObservation = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateMenuBar() }
        }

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
        notifyItem = NSMenuItem(title: "使用率が高いときに通知", action: #selector(toggleNotify), keyEquivalent: "")
        notifyItem.target = self
        menu.addItem(notifyItem)
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        refresh()
        fetchCodexIfNeeded()
        requestNotificationAuthorization()
        // 1分ごとに再描画し，問い合わせが要るかを判定する．メニューを開いている間も動くよう common モードに登録する．
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.fetchCodexIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: 更新

    private func refresh() {
        model.now = Date().timeIntervalSince1970
        updateMenuBar()
        panelHost.frame.size = panelHost.fittingSize
        notifier.check(codex: model.codex, now: model.now)
    }

    // MARK: Codex

    /// 契機を満たしていれば，codex コマンドで Codex の利用枠を取得する．
    /// 一度も成功していない間（起動直後を含む）は，走査せずに取得する．
    /// 成功した後は，セッション記録に新しい更新があるときだけ取得する．
    /// セッション記録の走査とコマンドの実行はメインスレッドの外で行う．
    private func fetchCodexIfNeeded() {
        guard !codexDisabled else {
            model.status = "利用枠の取得は無効です"
            return
        }
        guard !codexFetching,
              Codex.isDue(now: Date().timeIntervalSince1970, lastStartedAt: lastCodexStartedAt) else { return }
        guard let executable = Codex.codexPath(
                environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory(),
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        else {
            model.status = "Codex CLI が見つかりません"
            refresh()
            return
        }
        codexFetching = true
        Task {
            defer { codexFetching = false }
            let hasSucceeded = model.codex != nil
            var activity: Double?
            if hasSucceeded {
                let directory = codexSessionsDirectory
                activity = await Self.background { Codex.latestSessionActivity(in: directory) }
            }
            guard Codex.shouldFetch(
                now: Date().timeIntervalSince1970, latestSessionActivity: activity,
                lastStartedAt: lastCodexStartedAt, hasSucceeded: hasSucceeded)
            else { return }
            lastCodexStartedAt = Date().timeIntervalSince1970
            if !hasSucceeded { model.status = "利用枠を取得中…" }
            guard let output = await Self.background({ Codex.run(executable: executable) }),
                  let windows = Codex.parse(output)
            else {
                model.status = "取得できませんでした。Codex CLI のログイン状態と接続を確認してください。"
                refresh()
                return
            }
            model.status = ""
            // 取得した値はそのまま採用する
            model.codex = CodexState(windows: windows, fetchedAt: Date().timeIntervalSince1970)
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

    /// メニューバーの画像（文字の後ろに使用率バー）を作り直す．
    private func updateMenuBar() {
        guard let button = statusItem.button else { return }
        let segments = Codex.menuBarSegments(model.codex, now: model.now)
        let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        button.image = GaugeImage.make(segments: segments, dark: dark)
        button.setAccessibilityLabel(segments.map(\.text).joined(separator: " "))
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
