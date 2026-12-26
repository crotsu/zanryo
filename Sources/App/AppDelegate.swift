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
    /// Antigravity の取得の状態．「Ag」のチェックが外れている間（と ZANRYO_DISABLE_ANTIGRAVITY=1 のとき）は nil（節も区画も出さない）
    @Published var antigravity: AntigravityStatus?
    /// メニューバーに出す項目の選び（パネルの「メニューバーに表示」のチェックリスト）
    @Published var selection = MenuBarSelection.all
    @Published var now = Date().timeIntervalSince1970
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = Model()
    private var statusItem: NSStatusItem!
    private var panelHost: NSHostingView<PanelView>!
    private var loginItem: NSMenuItem!
    private var notifyItem: NSMenuItem!
    /// 「メニューバーに表示」のチェックリストの項目（MenuBarItem の並び）
    private var selectionItems: [MenuBarItem: NSMenuItem] = [:]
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

    // Antigravity の週の利用枠の取得（仕様書 6.8）
    /// いつ agy を動かすかの判定（チェック，取得の最中か，期限，agy の場所，世代の番号）．判定は Core に置く
    private var antigravitySchedule = AntigravitySchedule()
    /// 動いている agy の持ち手．アプリの終了とチェックを外したときに止める
    private var antigravityProcess: AntigravityProcess?
    /// SIGTERM，SIGINT，SIGHUP を受けるもの．AppKit はこれらのシグナルで終わるときに applicationWillTerminate を呼ばないため，
    /// 受けたら NSApp.terminate を呼び，同じ後始末（agy を止める）を通す
    private var signalSources: [DispatchSourceSignal] = []
    /// 環境変数 ZANRYO_DISABLE_ANTIGRAVITY=1 で Antigravity の取得と表示を止められる（検証用）．
    private let antigravityDisabled = Antigravity.isDisabled(environment: ProcessInfo.processInfo.environment)

    /// チェックリストを保存する場所．環境変数 ZANRYO_DEFAULTS_SUITE で切り替えられる（検証用．導入済みのアプリの設定に書かないため）
    private let settings: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["ZANRYO_DEFAULTS_SUITE"], !suite.isEmpty,
           let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        return .standard
    }()

    /// latest.json を置くディレクトリ．環境変数 ZANRYO_DATA_DIR で切り替えられる（検証用）．
    private let dataDirectory: URL = {
        if let dir = ProcessInfo.processInfo.environment["ZANRYO_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("zanryo", isDirectory: true)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignals()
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
        // メニューバーに出す項目のチェックリスト．押すとすぐ反映し，UserDefaults に保存する
        let selectionMenu = NSMenu()
        for item in MenuBarItem.allCases {
            let menuItem = NSMenuItem(title: item.title, action: #selector(toggleMenuBarItem(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.rawValue
            selectionMenu.addItem(menuItem)
            selectionItems[item] = menuItem
        }
        let selectionItem = NSMenuItem(title: "メニューバーに表示", action: nil, keyEquivalent: "")
        selectionItem.submenu = selectionMenu
        menu.addItem(selectionItem)
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        model.selection = MenuBarSelection.load(from: settings)
        updateSelectionItems()
        restoreState()
        setAntigravityEnabled(antigravityEnabled)
        refresh()
        probeIfNeeded()
        fetchCodexIfNeeded()
        fetchAntigravityIfNeeded()
        requestNotificationAuthorization()
        startWatching()
        // 1分ごとに再描画し，問い合わせが要るかを判定する．メニューを開いている間も動くよう common モードに登録する．
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.probeIfNeeded()
                self?.fetchCodexIfNeeded()
                self?.fetchAntigravityIfNeeded()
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
        notifier.check(
            state: model.state, codex: model.codex, antigravity: model.antigravity?.state, now: model.now)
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

    /// 起動時に，保存した問い合わせの記録と latest.json から値を作る（仕様書 6.5 の起動直後の扱い）．
    /// probe.json が無い，壊れている場合は，前回の問い合わせが無いものとして扱う．
    private func restoreState() {
        let record = ProbeRecord.load(from: probeRecordURL)?.restored(now: Date().timeIntervalSince1970)
        probeRecord = record ?? ProbeRecord()
        model.state = UsageState.startup(
            latest: Snapshot.load(from: dataDirectory.appendingPathComponent("latest.json")), probe: record)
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

    // MARK: Antigravity

    /// 「Ag」にチェックが入っていて，取得を止めていないか．外れている間は agy を一度も動かさない
    private var antigravityEnabled: Bool { !antigravityDisabled && model.selection.contains(.antigravity) }

    /// チェックの状態を判定に渡す（起動時とチェックを切り替えたとき）．入れたときは agy を探し直し，すぐ取るようにする．
    /// 外したときは，動いている agy を待たずに終わらせ，値を捨てて，節と区画を出さない．
    private func setAntigravityEnabled(_ enabled: Bool) {
        let found = antigravitySchedule.setEnabled(enabled) {
            Antigravity.agyPath(
                environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory(),
                isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        }
        if enabled {
            model.antigravity = AntigravityStatus(executableMissing: !found)
        } else {
            antigravityProcess?.cancel()
            model.antigravity = nil
        }
    }

    /// 契機（仕様書 6.8．起動時とチェックを入れたときに1回，その後は5分ごと）を満たしていれば，agy で週の使用率を取る．
    /// 判定は Core の `AntigravitySchedule` が行う．実行はメインスレッドの外で行い，30秒で打ち切る．
    /// 記録は `--log-file` でデータの置き場所の1つのファイルに書かせる．
    private func fetchAntigravityIfNeeded() {
        guard let (executable, generation) = antigravitySchedule.begin(now: Date().timeIntervalSince1970) else { return }
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let logFile = dataDirectory.appendingPathComponent(Antigravity.logFileName).path
        let process = AntigravityProcess()
        antigravityProcess = process
        Task {
            let result = await Self.background {
                Antigravity.fetch(executable: executable, logFile: logFile, process: process)
            }
            if antigravityProcess === process { antigravityProcess = nil }
            // 取得の間にチェックを切り替えていたら，結果を使わない（入れ直していれば，すぐ取り直す）
            if antigravitySchedule.finish(generation: generation) {
                model.antigravity?.apply(result, at: Date().timeIntervalSince1970)
                refresh()
            }
            fetchAntigravityIfNeeded()
        }
    }

    /// 終了するときは，動いている agy のプロセスグループを待たずに終わらせ，一時的な出力ファイルを消す．
    func applicationWillTerminate(_ notification: Notification) {
        antigravityProcess?.cancel()
    }

    /// SIGTERM（`pkill -x zanryo` など），SIGINT，SIGHUP を受けたら，agy を止めてから NSApp.terminate で終わる．
    /// シグナルの既定の動作（すぐ終わる）は止め，メインキューで受ける．
    private func handleTerminationSignals() {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    // メニューを開いている間などに terminate がすぐ進まなくても，agy は先に止める
                    self?.antigravityProcess?.cancel()
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signalSources.append(source)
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
        // Claude Code の区画の右に，Codex の区画（取得できているときだけ）を並べる．
        // Claude Code の値が無く Codex の区画があるときは，5h と週を出さない
        // （区画と読み上げの文字列は Core の `Display.menuBarContent` が決める）
        // 並びは 5h，週，Fa，Cx，Ag．チェックの外れている項目は出さない．出す区画が無ければ目印を出す
        let content = Display.menuBarContent(
            model.state, codex: model.codex, antigravity: model.antigravity?.state,
            selection: model.selection, now: model.now)
        let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        button.image = GaugeImage.make(content, dark: dark)
        button.setAccessibilityLabel(content.accessibilityText)
        // 検証用: 環境変数 ZANRYO_MENUBAR_TEXT_FILE があれば，読み上げの文字列をそのファイルに書く（毎回上書き）．
        // 項目がメニューバーの見えない側に入ったときにも，出している区画を確かめられるようにする
        if let path = ProcessInfo.processInfo.environment["ZANRYO_MENUBAR_TEXT_FILE"], !path.isEmpty {
            try? (content.accessibilityText + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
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

    /// チェックリストのチェックを付け直す．
    private func updateSelectionItems() {
        for (item, menuItem) in selectionItems {
            menuItem.state = model.selection.contains(item) ? .on : .off
        }
    }

    @objc private func toggleMenuBarItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let item = MenuBarItem(rawValue: raw) else { return }
        model.selection.toggle(item)
        model.selection.save(to: settings)
        updateSelectionItems()
        if item == .antigravity { setAntigravityEnabled(antigravityEnabled) }
        refresh()
        if item == .antigravity { fetchAntigravityIfNeeded() }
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
