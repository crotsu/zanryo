import Foundation

/// 問い合わせ（仕様書 6.5）．claude コマンドを非対話モードで1回実行し，その出力から使用率を読む．
/// UI に依存しない部分（引数，コマンドの実行，出力の読み取り，契機の判定，コマンドの場所の探索）を置く．
/// いつ実行するかは App が決める．このコード自身は通信せず，認証情報も読まない（起動した claude コマンドが行う）．
public enum Probe {
    /// 前回の問い合わせの開始から次の問い合わせまでに空ける時間（秒）
    public static let minimumInterval: Double = 300
    /// ステータスライン由来の記録がこの時間（秒）以内に更新されていれば問い合わせない
    public static let statuslineFreshness: Double = 300
    /// 問い合わせを打ち切るまでの時間（秒）
    public static let timeout: Double = 30

    /// claude コマンドに渡す引数．セッションを保存せず，設定，フック，MCP，ツールを読み込まない最小の構成．
    public static let arguments: [String] = [
        "-p", "ok",
        "--model", "haiku",
        "--output-format", "stream-json",
        "--verbose",
        "--setting-sources", "",
        "--tools", "",
        "--system-prompt", "Reply with ok.",
        "--no-session-persistence",
        "--strict-mcp-config",
    ]

    // MARK: 実行

    /// コマンドを1回実行し，標準出力を返す．起動できない場合と時間切れの場合は nil．
    /// 終了コードは見ない（利用枠の上限に達したときなど，0以外で終わっても `rate_limit_event` が
    /// 出力されていれば読み取りに回すため）．値を読み取れたかどうかは `parse` の結果で決まる．
    /// 終わるまで戻らないため，メインスレッドの外で呼ぶ．
    public static func run(
        executable: String, arguments: [String] = Probe.arguments, timeout: Double = Probe.timeout
    ) -> Data? {
        let fileManager = FileManager.default
        // 標準出力は一時ファイルで受ける（パイプと違い，読み手が詰まって止まることがない）
        let outputURL = fileManager.temporaryDirectory
            .appendingPathComponent("zanryo-probe-\(UUID().uuidString).out")
        guard fileManager.createFile(atPath: outputURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL)
        else { return nil }
        defer {
            try? output.close()
            try? fileManager.removeItem(at: outputURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // 作業ディレクトリの設定や CLAUDE.md を拾わないよう，一時ディレクトリで動かす
        process.currentDirectoryURL = fileManager.temporaryDirectory
        process.standardInput = FileHandle.nullDevice  // 標準入力は閉じる
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return nil }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
            return nil
        }
        return try? Data(contentsOf: outputURL)
    }

    // MARK: 出力の読み取り

    /// 標準出力（1行に1つのJSON）から `rate_limit_event` の `rate_limit_info.unifiedWindows` を読む．
    /// 使用率 = utilization × 100．読める枠が1つも無ければ nil を返す．
    /// 関係ない行，壊れた行，項目が欠けた枠は無視する．該当する行が複数あれば，枠ごとに後の行を使う．
    /// 同じ `rate_limit_info` の `usageScopes`（モデル専用の枠．仕様書 6.7）も読む．
    /// 読めた行のうち後の行のものを使い，どの行でも読めなければ nil のままにする．
    public static func parse(_ output: Data) -> Snapshot? {
        var result = Snapshot()
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let root = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  root["type"] as? String == "rate_limit_event",
                  let info = root["rate_limit_info"] as? [String: Any],
                  let windows = info["unifiedWindows"] as? [String: Any]
            else { continue }
            if let w = window(windows["five_hour"]) { result.fiveHour = w }
            if let w = window(windows["seven_day"]) { result.sevenDay = w }
            if let scopes = ModelScope.parse(info["usageScopes"]) { result.modelScopes = scopes }
        }
        return result.fiveHour == nil && result.sevenDay == nil ? nil : result
    }

    private static func window(_ value: Any?) -> RateWindow? {
        guard let dict = value as? [String: Any],
              let utilization = Snapshot.number(dict["utilization"]),
              let resets = Snapshot.number(dict["resetsAt"])
        else { return nil }
        return RateWindow(usedPercentage: utilization * 100, resetsAt: resets)
    }

    // MARK: 契機

    /// 契機のうち，セッション記録を走査しなくても分かる2つの条件．
    /// - 前回の問い合わせの開始から5分以上たっている（成功・失敗を問わない．前回が無ければ満たす）
    /// - ステータスライン由来の記録が5分以内に更新されていない（記録が無ければ満たす）
    public static func isDue(now: Double, statuslineUpdatedAt: Double?, lastStartedAt: Double?) -> Bool {
        if let started = lastStartedAt, now - started < minimumInterval { return false }
        if let updated = statuslineUpdatedAt, now - updated <= statuslineFreshness { return false }
        return true
    }

    /// いま問い合わせるべきかを返す．`isDue` の条件に加えて，次のすべてを求める．
    /// - セッション記録の最も新しい更新時刻が，手元の値の最終更新（ステータスライン由来の `updated_at` と
    ///   前回の問い合わせ成功時刻の新しい方）より後であり，かつ前回の問い合わせの開始（成功・失敗を問わない）より後である．
    ///   後者により，失敗した後は新しい利用があるまで再試行しない．
    /// - いま動いている5時間枠がありうる（`hasActiveWindow`）．問い合わせが新しい5時間枠を始めないようにする．
    /// セッション記録が無ければ問い合わせない．
    /// - Parameters:
    ///   - latestSessionActivity: セッション記録（`*.jsonl`）の最も新しい更新時刻．無ければ nil
    ///   - statuslineUpdatedAt: ステータスライン由来の `updated_at`
    ///   - lastSucceededAt: 前回の問い合わせが成功した（値を読み取れた）時刻
    ///   - lastStartedAt: 前回の問い合わせを始めた時刻
    ///   - fiveHourResetsAt: 保持している5時間枠のリセット時刻．無ければ nil
    public static func shouldProbe(
        now: Double, latestSessionActivity: Double?, statuslineUpdatedAt: Double?,
        lastSucceededAt: Double?, lastStartedAt: Double?, fiveHourResetsAt: Double? = nil
    ) -> Bool {
        guard isDue(now: now, statuslineUpdatedAt: statuslineUpdatedAt, lastStartedAt: lastStartedAt),
              let activity = latestSessionActivity
        else { return false }
        // 手元の値と前回の試行のどれよりも後に利用があったときだけ問い合わせる
        if let latest = [statuslineUpdatedAt, lastSucceededAt, lastStartedAt].compactMap({ $0 }).max(),
           activity <= latest {
            return false
        }
        return hasActiveWindow(now: now, latestSessionActivity: activity, fiveHourResetsAt: fiveHourResetsAt)
    }

    /// 5時間枠の長さ（秒）
    public static let fiveHourWindow: Double = 5 * 3600

    /// 最後の利用を含む5時間枠が，いまも動いている可能性があるかを返す．無いと分かるときは false．
    /// - 最後の利用が5時間より前: その利用を含む枠は，遅くとも利用の5時間後に終わっている．
    /// - 保持している5時間枠のリセット時刻を過ぎていて，最後の利用がそのリセット時刻より前:
    ///   その枠は終わっており，リセットの後に利用が無いので，新しい枠も始まっていない．
    /// どちらでもなければ true（いま使っているときを含む）．
    public static func hasActiveWindow(now: Double, latestSessionActivity activity: Double, fiveHourResetsAt: Double?) -> Bool {
        if now - activity >= fiveHourWindow { return false }
        if let resets = fiveHourResetsAt, resets <= now, activity < resets { return false }
        return true
    }

    // MARK: コマンドの場所

    /// claude コマンドを探す候補．環境変数 ZANRYO_CLAUDE_PATH，`~/.local/bin/claude`，
    /// `/opt/homebrew/bin/claude`，`/usr/local/bin/claude` の順．
    public static func candidatePaths(environment: [String: String], home: String) -> [String] {
        var paths: [String] = []
        if let custom = environment["ZANRYO_CLAUDE_PATH"], !custom.isEmpty { paths.append(custom) }
        paths.append((home as NSString).appendingPathComponent(".local/bin/claude"))
        paths.append("/opt/homebrew/bin/claude")
        paths.append("/usr/local/bin/claude")
        return paths
    }

    /// 候補のうち，最初に実行できるものを返す．見つからなければ nil．
    public static func claudePath(
        environment: [String: String], home: String, isExecutable: (String) -> Bool
    ) -> String? {
        candidatePaths(environment: environment, home: home).first(where: isExecutable)
    }

    // MARK: セッション記録

    /// セッション記録の置き場所．環境変数 ZANRYO_PROJECTS_DIR があればそれを使う（検証用）．
    public static func projectsDirectory(environment: [String: String], home: String) -> String {
        if let custom = environment["ZANRYO_PROJECTS_DIR"], !custom.isEmpty { return custom }
        return (home as NSString).appendingPathComponent(".claude/projects")
    }

    /// ディレクトリ以下の `*.jsonl` のうち，最も新しい更新時刻（Unix秒）を返す．無ければ nil．
    /// 見るのは更新時刻だけで，ファイルの中身は開かない．時間がかかりうるためメインスレッドの外で呼ぶ．
    public static func latestSessionActivity(in directory: URL) -> Double? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        else { return nil }
        var latest: Double?
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate?.timeIntervalSince1970
            else { continue }
            latest = max(latest ?? modified, modified)
        }
        return latest
    }
}
