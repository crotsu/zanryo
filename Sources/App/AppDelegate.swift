import AppKit
import ServiceManagement
import SwiftUI
import ZanryoCore

/// パネルに渡す表示用の状態．
@MainActor
final class Model: ObservableObject {
    @Published var state = UsageState()
    /// Codex の利用枠．一度も取得できていない間は nil（区画も節も出さない）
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
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var appearanceObservation: NSKeyValueObservation?

    // 問い合わせ（仕様書 6.5）
    /// 走査または問い合わせの最中か（同時に2つ走らせない）
    private var probing = false
    /// 前回の問い合わせの記録（開始時刻，成功時刻，得た値）．probe.json に保存し，起動時に読み戻す
    private var probeRecord = ProbeRecord()
    /// 環境変数 ZANRYO_DISABLE_PROBE=1 で問い合わせを止められる（検証用）．
    private let probeDisabled = ProcessInfo.processInfo.environment["ZANRYO_DISABLE_PROBE"] == "1"
    /// セッション記録の置き場所．更新時刻だけを見る．
    private let projectsDirectory = URL(
        fileURLWithPath: Probe.projectsDirectory(
            environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()),
        isDirectory: true)

    // Codex の利用枠の取得（仕様書 6.6）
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

        restoreProbeRecord()
        refresh()
        probeIfNeeded()
        fetchCodexIfNeeded()
        requestNotificationAuthorization()
        startWatching()
        // 1分ごとに再描画し，問い合わせが要るかを判定する．メニューを開いている間も動くよう common モードに登録する．
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.probeIfNeeded()
                self?.fetchCodexIfNeeded()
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
        updateMenuBar()
        panelHost.frame.size = panelHost.fittingSize
        notifier.check(state: model.state, codex: model.codex, now: model.now)
    }

    // MARK: 問い合わせ

    /// 契機（仕様書 6.5）を満たしていれば，claude コマンドで使用率を問い合わせる．
    /// セッション記録の走査とコマンドの実行はメインスレッドの外で行う．
    private func probeIfNeeded() {
        guard !probeDisabled, !probing,
              Probe.isDue(
                now: Date().timeIntervalSince1970, statuslineUpdatedAt: model.state.updatedAt,
                lastStartedAt: probeRecord.startedAt),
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
                lastSucceededAt: model.state.probedAt, lastStartedAt: probeRecord.startedAt,
                fiveHourResetsAt: model.state.fiveHour?.resetsAt)
            else { return }
            probeRecord.startedAt = now
            saveProbeRecord()
            // 成功かどうかは，値を読み取れたかどうかで決める（終了コードは見ない）．
            // 読み取れなければ黙って無視し，今の値を維持する
            guard let output = await Self.background({ Probe.run(executable: executable) }),
                  let snapshot = Probe.parse(output)
            else { return }
            let succeededAt = Date().timeIntervalSince1970
            model.state.applyProbe(snapshot, at: succeededAt)
            probeRecord.applyProbe(snapshot, at: succeededAt)
            saveProbeRecord()
            refresh()
        }
    }

    private var probeRecordURL: URL { dataDirectory.appendingPathComponent(ProbeRecord.fileName) }

    /// 保存した問い合わせの記録を読み戻す．無い，壊れている場合は，前回の問い合わせが無いものとして扱う．
    private func restoreProbeRecord() {
        guard var record = ProbeRecord.load(from: probeRecordURL) else { return }
        // 時計のずれで未来の時刻になっていたら，いまに縮める（問い合わせがいつまでも止まらないように）
        let now = Date().timeIntervalSince1970
        if let started = record.startedAt, started > now { record.startedAt = now }
        probeRecord = record
        if let succeededAt = record.succeededAt {
            model.state.applyProbe(record.values, at: succeededAt)
        }
    }

    /// 問い合わせの記録を保存する．書けなくても動作は続ける（次の起動で前回の問い合わせが無いものとして扱うだけ）．
    private func saveProbeRecord() {
        try? probeRecord.save(to: probeRecordURL)
    }

    // MARK: Codex

    /// 契機（仕様書 6.6）を満たしていれば，codex コマンドで Codex の利用枠を取得する．
    /// 一度も成功していない間（起動直後を含む）は，走査せずに取得する．
    /// 成功した後は，セッション記録に新しい更新があるときだけ取得する．
    /// セッション記録の走査とコマンドの実行はメインスレッドの外で行う．
    private func fetchCodexIfNeeded() {
        guard !codexDisabled, !codexFetching,
              Codex.isDue(now: Date().timeIntervalSince1970, lastStartedAt: lastCodexStartedAt),
              let executable = Codex.codexPath(
                environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory(),
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return }
        codexFetching = true
        Task {
            defer { codexFetching = false }
            let hasSucceeded = model.codex != nil
            var activity: Double?
            if hasSucceeded {
                let directory = codexSessionsDirectory
                activity = await Self.background { Probe.latestSessionActivity(in: directory) }
            }
            guard Codex.shouldFetch(
                now: Date().timeIntervalSince1970, latestSessionActivity: activity,
                lastStartedAt: lastCodexStartedAt, hasSucceeded: hasSucceeded)
            else { return }
            lastCodexStartedAt = Date().timeIntervalSince1970
            // 起動できない，時間切れ，読めない応答は黙って無視し，今の値を維持する
            guard let output = await Self.background({ Codex.run(executable: executable) }),
                  let windows = Codex.parse(output)
            else { return }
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
        // Claude Code の区画の右に，Codex の区画（取得できているときだけ）を並べる
        let groups = [
            Display.menuBarSegments(model.state, now: model.now),
            Codex.menuBarSegments(model.codex, now: model.now),
        ]
        let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        button.image = GaugeImage.make(groups: groups, dark: dark)
        button.setAccessibilityLabel(groups.joined().map(\.text).joined(separator: " "))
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
