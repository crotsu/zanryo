import Foundation

/// Antigravity の週の枠1つ（モデルのグループごとに1つ）．
public struct AntigravityWindow: Equatable, Sendable {
    /// グループの名前（応答の `name` をそのまま）．無ければ nil
    public var groupName: String?
    /// 残りの割合（`remaining_fraction`．0〜1 の外の値もそのまま持ち，使用率を出すときに収める）
    public var remainingFraction: Double
    /// リセット時刻（Unix秒）．応答に無い（使っていない枠など）ときは nil（未定）
    public var resetsAt: Double?

    public init(groupName: String?, remainingFraction: Double, resetsAt: Double?) {
        self.groupName = groupName
        self.remainingFraction = remainingFraction
        self.resetsAt = resetsAt
    }

    /// 使用率（0〜100 に収める前の値）= (1 − remaining_fraction) × 100
    public var usedPercentage: Double { (1 - remainingFraction) * 100 }

    /// リセット時刻を過ぎたか．リセット時刻が未定なら false．
    public func isReset(now: Double) -> Bool {
        resetsAt.map { now >= $0 } ?? false
    }

    /// 使用率（整数%）．0〜100 に収めて丸める（Claude Code，Codex と同じ丸め方）．リセット時刻を過ぎた枠は 0．
    public func usedPercent(now: Double) -> Int {
        if isReset(now: now) { return 0 }
        return Int(min(max(usedPercentage, 0), 100).rounded())
    }

    /// 通知の判定に使う枠（リセット時刻が分かるときだけ）．
    var rateWindow: RateWindow? {
        resetsAt.map { RateWindow(usedPercentage: usedPercentage, resetsAt: $0) }
    }
}

/// Antigravity の週の枠について，最後に取得できた値．
public struct AntigravityState: Equatable, Sendable {
    /// 週の枠．応答のグループの順
    public var windows: [AntigravityWindow]
    /// 取得に成功した時刻
    public var fetchedAt: Double

    public init(windows: [AntigravityWindow], fetchedAt: Double) {
        self.windows = windows
        self.fetchedAt = fetchedAt
    }
}

/// 取得に失敗した理由（短いもの）．agy の標準エラーや出力の中身は持たない．
public enum AntigravityFailure: Error, Equatable, Sendable {
    /// agy を起動できなかった
    case launchFailed
    /// 30秒で終わらなかった
    case timedOut
    /// 終了コードが0でなかった
    case exitStatus(Int32)
    /// 出力を読めなかった（JSON でない，形が違う，status が SUCCESS でない）
    case unreadable

    /// パネルに出す短い理由
    public var reason: String {
        switch self {
        case .launchFailed: "起動できませんでした"
        case .timedOut: "時間切れ"
        case .exitStatus(let code): "終了コード \(code)"
        case .unreadable: "応答を読めませんでした（サインインや通信を確認してください）"
        }
    }
}

/// Antigravity の取得の状態（パネルに出すもの一式）．「Ag」のチェックが外れている間は持たない．
public struct AntigravityStatus: Equatable, Sendable {
    /// 最後に取得できた値．一度も取れていなければ nil
    public var state: AntigravityState?
    /// agy が見つからなかったか
    public var executableMissing: Bool
    /// 最後の取得が失敗したときの理由と時刻．成功したら消す
    public var failure: AntigravityFailure?
    public var failedAt: Double?

    public init(
        state: AntigravityState? = nil, executableMissing: Bool = false,
        failure: AntigravityFailure? = nil, failedAt: Double? = nil
    ) {
        self.state = state
        self.executableMissing = executableMissing
        self.failure = failure
        self.failedAt = failedAt
    }

    /// 取得の結果を取り込む．成功なら値を置き換えて失敗を消す．失敗なら前の値を残し，理由と時刻を持つ．
    public mutating func apply(_ result: Result<[AntigravityWindow], AntigravityFailure>, at time: Double) {
        executableMissing = false
        switch result {
        case .success(let windows):
            state = AntigravityState(windows: windows, fetchedAt: time)
            failure = nil
            failedAt = nil
        case .failure(let reason):
            failure = reason
            failedAt = time
        }
    }
}

/// Antigravity の使用率が高くなったことを知らせる通知1件．
public struct AntigravityNotice: Equatable, Sendable {
    /// 通知済みの記録のキーに使う名前（グループの名前．無ければ空文字）
    public var key: String
    /// 通知の対象になった枠のリセット時刻（通知済みの記録に使う）
    public var resetsAt: Double
    public var title: String
    public var body: String
}

/// Antigravity の週の利用枠の取得（仕様書 6.8）．Antigravity CLI（`agy`）の `agy usage --json` を動かし，
/// その標準出力だけから値を読む．このコード自身は通信せず，認証情報や Antigravity の設定ファイルも読まない．
/// agy の記録は `--log-file` で zanryo のデータの置き場所の1つのファイルに書かせ，その中身は読まない．
public enum Antigravity {
    /// 前回の取得の開始から次の取得までに空ける時間（秒）
    public static let minimumInterval: Double = 300
    /// 取得を打ち切るまでの時間（秒）
    public static let timeout: Double = 30
    /// agy の記録を書かせるファイルの名前（データの置き場所の中．agy が毎回上書きする）
    public static let logFileName = "agy.log"

    /// agy に渡す引数．`--log-file` はサブコマンドの前に置く（後ろに置くと agy は未定義のフラグとして失敗する）．
    public static func arguments(logFile: String) -> [String] {
        ["--log-file", logFile, "usage", "--json"]
    }

    // MARK: 実行

    /// agy を1回実行し，標準出力を返す．起動できない，時間切れ，終了コードが0でないときは失敗．
    /// 子のプロセスは自分のプロセスグループで動かし，時間切れのときはグループごと終わらせる（agy が起こした子も残さない）．
    /// 標準入力は閉じ，標準エラーは捨てる（中身を読まない）．終わるまで戻らないため，メインスレッドの外で呼ぶ．
    public static func run(
        executable: String, arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Double = Antigravity.timeout
    ) -> Result<Data, AntigravityFailure> {
        let fileManager = FileManager.default
        // 標準出力は一時ファイルで受ける（パイプと違い，読み手が詰まって止まることがない）
        let outputPath = fileManager.temporaryDirectory
            .appendingPathComponent("zanryo-agy-\(UUID().uuidString).out").path
        defer { try? fileManager.removeItem(atPath: outputPath) }

        var env = environment
        env["PATH"] = Codex.childPath(executable: executable, existing: env["PATH"])

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, outputPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        // 作業ディレクトリの設定を拾わないよう，一時ディレクトリで動かす
        posix_spawn_file_actions_addchdir_np(&actions, fileManager.temporaryDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // 新しいプロセスグループで動かし，打ち切るときにグループごと終わらせられるようにする．
        // 親から受け継いだシグナルの扱いも既定に戻す
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var spawned: pid_t = 0
        guard posix_spawn(&spawned, executable, &actions, &attributes, argv, envp) == 0 else {
            return .failure(.launchFailed)
        }
        let pid = spawned

        // 終了を別のスレッドで待つ
        let status = ExitStatus()
        let exited = DispatchSemaphore(value: 0)
        Thread {
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) == -1, errno == EINTR {}
            status.set(raw)
            exited.signal()
        }.start()

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            // グループごと終わらせる．終わらなければ強制的に終わらせる
            kill(-pid, SIGTERM)
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(-pid, SIGKILL)
                exited.wait()
            }
            // 本体が先に終わっても，グループに残った子を終わらせる
            kill(-pid, SIGKILL)
            return .failure(.timedOut)
        }
        let raw = status.value
        // WIFEXITED と WEXITSTATUS（Swift から使えないマクロ）
        guard raw & 0x7f == 0 else { return .failure(.exitStatus(-1)) }
        let code = (raw >> 8) & 0xff
        guard code == 0 else { return .failure(.exitStatus(code)) }
        guard let data = fileManager.contents(atPath: outputPath) else { return .failure(.unreadable) }
        return .success(data)
    }

    private final class ExitStatus: @unchecked Sendable {
        private let lock = NSLock()
        private var raw: Int32 = 0
        func set(_ value: Int32) { lock.withLock { raw = value } }
        var value: Int32 { lock.withLock { raw } }
    }

    /// 実行して読む．失敗の理由を返す．
    public static func fetch(
        executable: String, logFile: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Double = Antigravity.timeout
    ) -> Result<[AntigravityWindow], AntigravityFailure> {
        run(executable: executable, arguments: arguments(logFile: logFile), environment: environment, timeout: timeout)
            .flatMap { data in parse(data).map { .success($0) } ?? .failure(.unreadable) }
    }

    // MARK: 出力の読み取り

    /// `agy usage --json` の標準出力（JSON 1つ）から，週の枠を読む．
    /// `status` が "SUCCESS" で `command.data.groups` が配列のときだけ読み，それ以外は nil．
    /// 各グループの `buckets` のうち，`window` が "weekly" のものだけを使う（5時間の枠は使わない）．
    /// グループや枠の選び方に `id` や `name` の決まった文字列は使わない．
    /// `remaining_fraction` が無い，数でない枠は使わない．`reset_time` は ISO 8601 として読み，無い・読めないときは未定．
    /// 読むのは グループの `name`，枠の `window`，`remaining_fraction`，`reset_time` だけ．
    public static func parse(_ output: Data) -> [AntigravityWindow]? {
        guard let root = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any],
              root["status"] as? String == "SUCCESS",
              let command = root["command"] as? [String: Any],
              let data = command["data"] as? [String: Any],
              let groups = data["groups"] as? [Any]
        else { return nil }
        var result: [AntigravityWindow] = []
        for case let group as [String: Any] in groups {
            let name = group["name"] as? String
            for case let bucket as [String: Any] in (group["buckets"] as? [Any]) ?? [] {
                guard bucket["window"] as? String == "weekly",
                      let remaining = Snapshot.number(bucket["remaining_fraction"])
                else { continue }
                result.append(AntigravityWindow(
                    groupName: name, remainingFraction: remaining, resetsAt: date(bucket["reset_time"])))
            }
        }
        return result
    }

    /// ISO 8601 の時刻（秒の小数あり・なし）を Unix秒にする．読めなければ nil．
    static func date(_ value: Any?) -> Double? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date.timeIntervalSince1970 }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)?.timeIntervalSince1970
    }

    // MARK: 契機

    /// いま取得するべきか．前回の取得が無い（起動直後，チェックを入れた直後）か，前回の取得の開始から5分以上たっている．
    public static func isDue(now: Double, lastStartedAt: Double?) -> Bool {
        guard let started = lastStartedAt else { return true }
        return now - started >= minimumInterval
    }

    // MARK: コマンドの場所

    /// agy コマンドを探す候補．Codex の探し方（環境変数，`/opt/homebrew/bin`，`/usr/local/bin`，`~/.local/bin`）に，
    /// PATH の各ディレクトリを足したもの．環境変数は ZANRYO_AGY_PATH．同じ場所は1回だけ．
    public static func candidatePaths(environment: [String: String], home: String) -> [String] {
        var paths: [String] = []
        func add(_ path: String) {
            if !path.isEmpty, !paths.contains(path) { paths.append(path) }
        }
        if let custom = environment["ZANRYO_AGY_PATH"], !custom.isEmpty { add(custom) }
        add("/opt/homebrew/bin/agy")
        add("/usr/local/bin/agy")
        add((home as NSString).appendingPathComponent(".local/bin/agy"))
        for dir in (environment["PATH"] ?? "").split(separator: ":") where dir.hasPrefix("/") {
            add((String(dir) as NSString).appendingPathComponent("agy"))
        }
        return paths
    }

    /// 候補のうち，最初に実行できるものを返す．見つからなければ nil．
    public static func agyPath(
        environment: [String: String], home: String, isExecutable: (String) -> Bool
    ) -> String? {
        candidatePaths(environment: environment, home: home).first(where: isExecutable)
    }

    /// 環境変数 ZANRYO_DISABLE_ANTIGRAVITY=1 で，Antigravity の取得と表示を止める（検証用）．
    public static func isDisabled(environment: [String: String]) -> Bool {
        environment["ZANRYO_DISABLE_ANTIGRAVITY"] == "1"
    }

    // MARK: 表示

    /// 使用率が最も高い週の枠（一番早く尽きそうなもの）．同じなら先のもの．枠が無ければ nil．
    public static func highest(_ state: AntigravityState?, now: Double) -> AntigravityWindow? {
        guard let windows = state?.windows else { return nil }
        var best: AntigravityWindow?
        for window in windows where best.map({ window.usedPercent(now: now) > $0.usedPercent(now: now) }) ?? true {
            best = window
        }
        return best
    }

    /// メニューバーに出す区画（"Ag"）．値は週の枠のうち使用率が最も高いもの．色もその値で決める．
    /// 一度も取得できていない，または週の枠が1つも無ければ区画は無い．
    public static func menuBarSegments(_ state: AntigravityState?, now: Double) -> [MenuBarSegment] {
        guard let window = highest(state, now: now) else { return [] }
        let used = window.usedPercent(now: now)
        return [MenuBarSegment(label: "Ag", value: Display.menuBarValueText(used), used: used)]
    }

    /// パネルでのグループの見出し．応答の名前をそのまま使い，無ければ「グループ N」．
    public static func groupTitle(_ window: AntigravityWindow, index: Int) -> String {
        if let name = window.groupName, !name.isEmpty { return name }
        return "グループ \(index + 1)"
    }

    /// パネルでのリセット時刻の文．未定なら「リセット時刻 未定」．
    public static func resetText(_ window: AntigravityWindow, now: Double, timeZone: TimeZone = .current) -> String {
        guard let resets = window.resetsAt else { return "リセット時刻 未定" }
        if now >= resets { return "リセット済み" }
        return "リセットまで \(Display.remainingTimeText(resetsAt: resets, now: now))（\(Display.dateTimeText(resets, timeZone: timeZone))）"
    }

    /// パネルに出す取得の状態の文．agy が見つからない，取得に失敗した，まだ取得していない，週の枠が無いとき．
    /// 値が取れていて最後の取得が成功していれば nil．
    public static func statusText(_ status: AntigravityStatus, timeZone: TimeZone = .current) -> String? {
        if status.executableMissing { return "agy が見つかりません" }
        if let failure = status.failure {
            let time = status.failedAt.map { " \(Display.timeText($0, timeZone: timeZone))" } ?? ""
            return "取得に失敗しました\(time)（\(failure.reason)）"
        }
        guard let state = status.state else { return "取得しています" }
        return state.windows.isEmpty ? "週の枠がありません" : nil
    }

    // MARK: 通知

    /// いま出すべき通知を返す．規則は Codex の週の枠と同じ（使用率80%以上で，同じ枠では1回だけ）．
    /// 枠はグループごとに分け，グループの名前で通知済みの記録を持つ．リセット時刻が未定の枠は，
    /// 同じ枠かどうかを決められないため通知しない．
    /// - Parameter notified: グループの名前ごとの，最後に通知した枠のリセット時刻
    public static func pendingNotices(
        state: AntigravityState?, now: Double, enabled: Bool, notified: [String: Double]
    ) -> [AntigravityNotice] {
        guard enabled, let state else { return [] }
        var seen: Set<String> = []
        return state.windows.compactMap { item in
            let key = item.groupName ?? ""
            guard seen.insert(key).inserted,
                  let window = item.rateWindow,
                  let used = LowNotice.usedIfDue(window, now: now, lastNotified: notified[key])
            else { return nil }
            let group = item.groupName.map { "（\($0)）" } ?? ""
            let time = Display.remainingTimeText(resetsAt: window.resetsAt, now: now)
            return AntigravityNotice(
                key: key, resetsAt: window.resetsAt,
                title: "Antigravityの週枠\(group)の使用率が\(LowNotice.threshold)%を超えました",
                body: "使用率 \(Display.percentText(used))．リセットまで \(time)")
        }
    }
}
