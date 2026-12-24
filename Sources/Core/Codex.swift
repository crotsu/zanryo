import Foundation

/// Codex の枠の種類．枠の長さ（`windowDurationMins`）から決める．
public enum CodexWindowKind: Equatable, Hashable, Sendable {
    case fiveHour      // 300分前後
    case week          // 10080分
    case hours(Int)    // それ以外で1日未満
    case days(Int)     // それ以外で1日以上

    /// 5時間枠とみなす長さ（分）の範囲
    public static let fiveHourRange: ClosedRange<Double> = 270...330
    /// 週枠の長さ（分）
    public static let weekMinutes: Double = 10080

    public init(durationMinutes minutes: Double) {
        if Self.fiveHourRange.contains(minutes) {
            self = .fiveHour
        } else if minutes == Self.weekMinutes {
            self = .week
        } else if minutes < 1440 {
            self = .hours(max(Int((minutes / 60).rounded()), 1))
        } else {
            self = .days(Int((minutes / 1440).rounded()))
        }
    }

    /// メニューバーで，枠が2つあるときに付ける短い名前（"5h"，"週"，"3h"，"2d"）
    public var shortName: String {
        switch self {
        case .fiveHour: "5h"
        case .week: "週"
        case .hours(let n): "\(n)h"
        case .days(let n): "\(n)d"
        }
    }

    /// パネルと通知で使う名前（"5時間枠"，"週枠"，"3時間枠"，"2日枠"）
    public var name: String {
        switch self {
        case .fiveHour: "5時間枠"
        case .week: "週枠"
        case .hours(let n): "\(n)時間枠"
        case .days(let n): "\(n)日枠"
        }
    }

    /// 通知済みの記録のキーに使う名前
    public var key: String {
        switch self {
        case .fiveHour: "fiveHour"
        case .week: "week"
        case .hours(let n): "hours\(n)"
        case .days(let n): "days\(n)"
        }
    }

    /// リセット時刻を日付つきで出すか（1日以上の枠）
    public var showsDate: Bool {
        switch self {
        case .fiveHour, .hours: false
        case .week, .days: true
        }
    }
}

/// Codex の1つの枠．
public struct CodexWindow: Equatable, Sendable {
    public var window: RateWindow
    /// 枠の長さ（分）
    public var durationMinutes: Double

    public init(usedPercentage: Double, resetsAt: Double, durationMinutes: Double) {
        self.window = RateWindow(usedPercentage: usedPercentage, resetsAt: resetsAt)
        self.durationMinutes = durationMinutes
    }

    public var kind: CodexWindowKind { CodexWindowKind(durationMinutes: durationMinutes) }
}

/// Codex の利用枠について，アプリが保持する値．取得した値をそのまま持つ．
public struct CodexState: Equatable, Sendable {
    /// 枠．primary，secondary の順（null でなかったものだけ）
    public var windows: [CodexWindow]
    /// 取得に成功した時刻
    public var fetchedAt: Double

    public init(windows: [CodexWindow], fetchedAt: Double) {
        self.windows = windows
        self.fetchedAt = fetchedAt
    }
}

/// Codex の使用率が高くなったことを知らせる通知1件．
public struct CodexNotice: Equatable, Sendable {
    public var kind: CodexWindowKind
    /// 通知の対象になった枠のリセット時刻（通知済みの記録に使う）
    public var resetsAt: Double
    public var title: String
    public var body: String
}

/// Codex の利用枠の取得．`codex app-server` を起動して利用枠を読む．
/// UI に依存しない部分（コマンドの実行，応答の読み取り，契機の判定，コマンドの場所の探索，表示と通知の判定）を置く．
/// このコード自身は通信せず，認証情報も読まない（起動した codex コマンドが行う）．
public enum Codex {
    /// 前回の取得の開始から次の取得までに空ける時間（秒）
    public static let minimumInterval: Double = 300
    /// 取得を打ち切るまでの時間（秒）
    public static let timeout: Double = 15
    /// codex コマンドに渡す引数
    public static let arguments: [String] = ["app-server"]
    /// 利用枠を読む要求に付ける id
    public static let requestID = 2

    /// 標準入力に書く内容（1行に1つのJSON）．モデルを呼ばない．
    public static let request = """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"zanryo","title":"zanryo","version":"1.0"}}}
        {"method":"initialized"}
        {"id":\(requestID),"method":"account/rateLimits/read"}

        """

    // MARK: 実行

    /// コマンドを起動して `input` を標準入力に書き，`isComplete` を満たす行が標準出力に現れたら終了させ，
    /// それまでの標準出力を返す．応答の前に標準出力が閉じた場合も，それまでの出力を返す
    /// （読めるかどうかは `parse` で決まる）．起動できない場合と時間切れの場合は nil．
    /// 終わるまで戻らないため，メインスレッドの外で呼ぶ．
    public static func run(
        executable: String, arguments: [String] = Codex.arguments, input: String = Codex.request,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Double = Codex.timeout,
        isComplete: @escaping @Sendable (Data) -> Bool = { Codex.isResponse(line: $0) }
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // codex が node などに依存するスクリプトでも動くよう，PATH を補う
        var environment = environment
        environment["PATH"] = childPath(executable: executable, existing: environment["PATH"])
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return nil }

        // 相手が先に終了していても SIGPIPE で落ちないようにして書く
        let writeFD = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        let bytes = Array(input.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes[written...].withUnsafeBytes { write(writeFD, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            written += n
        }

        // 標準出力を別のスレッドで読み，応答の行か終端が来たら知らせる
        let collector = OutputCollector(isComplete: isComplete)
        let done = DispatchSemaphore(value: 0)
        // 読み手が時間切れの後も残りうるため，読み手専用に複製した記述子を使い，読み手が閉じる
        let readFD = dup(stdout.fileHandleForReading.fileDescriptor)
        let reader = Thread {
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(readFD, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                if collector.append(buffer[0..<n]) { break }
            }
            close(readFD)
            done.signal()
        }
        reader.start()
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut

        // 標準入力を閉じて終了を促し，終わらなければ終了させる
        try? stdin.fileHandleForWriting.close()
        if exited.wait(timeout: .now() + 1) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        if timedOut {
            // 読み手は，書き手（子プロセスとその子）がすべて閉じるまで待つことがある．待たずに戻る
            // （読み手のスレッドは，終端が来たら自分で終わる）
            return nil
        }
        return collector.output
    }

    /// 標準出力をためて，行ごとに応答かどうかを調べる．
    private final class OutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var scanned = 0
        private let isComplete: @Sendable (Data) -> Bool

        init(isComplete: @escaping @Sendable (Data) -> Bool) { self.isComplete = isComplete }

        var output: Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }

        /// 追加し，応答の行がそろったら true を返す．
        func append(_ chunk: ArraySlice<UInt8>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            data.append(contentsOf: chunk)
            while let newline = data[scanned...].firstIndex(of: UInt8(ascii: "\n")) {
                let line = data[scanned..<newline]
                scanned = newline + 1
                if isComplete(Data(line)) { return true }
            }
            return false
        }
    }

    /// 子プロセスに渡す PATH．GUI アプリはシェルの PATH を持たないため，codex のあるディレクトリと，
    /// よくある場所を先頭に入れる（codex は `#!/usr/bin/env node` のスクリプトで，node を PATH から探す）．
    public static func childPath(executable: String, existing: String?) -> String {
        var entries: [String] = []
        func add(_ entry: String) {
            if !entry.isEmpty, !entries.contains(entry) { entries.append(entry) }
        }
        add((executable as NSString).deletingLastPathComponent)
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].forEach(add)
        (existing ?? "").split(separator: ":").map(String.init).forEach(add)
        return entries.joined(separator: ":")
    }

    // MARK: 応答の読み取り

    /// 利用枠を読む要求（id 2）への応答の行か．通知の行（`method` がある）や他の id の応答は違う．
    public static func isResponse(line: Data) -> Bool {
        response(line: line) != nil
    }

    private static func response(line: Data) -> [String: Any]? {
        guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              root["method"] == nil,
              let id = number(root["id"]), id == Double(requestID)
        else { return nil }
        return root
    }

    /// 標準出力（1行に1つのJSON）から，id 2 の応答の `result.rateLimits` の primary と secondary を読む．
    /// 読むのは usedPercent，windowDurationMins，resetsAt だけで，他の項目（アカウントIDなど）は読まない．
    /// null の枠と，項目が欠けた枠，型が合わない枠は無視する．読める枠が1つも無ければ nil を返す．
    /// 通知の行，壊れた行は無視する．応答が error のときは nil．
    public static func parse(_ output: Data) -> [CodexWindow]? {
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let root = response(line: Data(line)) else { continue }
            guard let result = root["result"] as? [String: Any],
                  let limits = result["rateLimits"] as? [String: Any]
            else { return nil }
            let windows = [limits["primary"], limits["secondary"]].compactMap(window)
            return windows.isEmpty ? nil : windows
        }
        return nil
    }

    private static func window(_ value: Any?) -> CodexWindow? {
        guard let dict = value as? [String: Any],
              let used = number(dict["usedPercent"]),
              let minutes = number(dict["windowDurationMins"]), minutes > 0,
              let resets = number(dict["resetsAt"])
        else { return nil }
        return CodexWindow(usedPercentage: used, resetsAt: resets, durationMinutes: minutes)
    }

    // MARK: 契機

    /// 契機のうち，セッション記録を走査しなくても分かる条件．
    /// 前回の取得が無い（起動直後）か，前回の取得の開始から5分以上たっている．
    public static func isDue(now: Double, lastStartedAt: Double?) -> Bool {
        guard let started = lastStartedAt else { return true }
        return now - started >= minimumInterval
    }

    /// いま取得するべきかを返す．前回の取得が無ければ（起動直後）取得する．
    /// その後は，前回の取得の開始（成功・失敗を問わない）から5分以上たっているときだけ取得する．
    /// 一度でも取得に成功した後は，セッション記録の最も新しい更新時刻が前回の取得の開始より後であることも要る．
    /// 一度も成功していない間は，セッション記録に関係なく取り直す．
    /// - Parameters:
    ///   - latestSessionActivity: セッション記録（`*.jsonl`）の最も新しい更新時刻．無ければ nil
    ///   - lastStartedAt: 前回の取得を始めた時刻
    ///   - hasSucceeded: 一度でも取得に成功したか
    public static func shouldFetch(
        now: Double, latestSessionActivity: Double?, lastStartedAt: Double?, hasSucceeded: Bool
    ) -> Bool {
        guard let started = lastStartedAt else { return true }
        guard isDue(now: now, lastStartedAt: started) else { return false }
        guard hasSucceeded else { return true }
        guard let activity = latestSessionActivity else { return false }
        return activity > started
    }

    // MARK: コマンドの場所

    /// codex コマンドを探す候補．環境変数 ZANRYO_CODEX_PATH，`/opt/homebrew/bin/codex`，
    /// `/usr/local/bin/codex`，`~/.local/bin/codex`，`~/.homebrew/bin/codex` の順．
    public static func candidatePaths(environment: [String: String], home: String) -> [String] {
        var paths: [String] = []
        if let custom = environment["ZANRYO_CODEX_PATH"], !custom.isEmpty { paths.append(custom) }
        paths.append("/opt/homebrew/bin/codex")
        paths.append("/usr/local/bin/codex")
        paths.append((home as NSString).appendingPathComponent(".local/bin/codex"))
        paths.append((home as NSString).appendingPathComponent(".homebrew/bin/codex"))
        return paths
    }

    /// 候補のうち，最初に実行できるものを返す．見つからなければ nil．
    public static func codexPath(
        environment: [String: String], home: String, isExecutable: (String) -> Bool
    ) -> String? {
        candidatePaths(environment: environment, home: home).first(where: isExecutable)
    }

    /// 環境変数 ZANRYO_DISABLE_CODEX=1 で，Codex の取得と表示を止める．
    public static func isDisabled(environment: [String: String]) -> Bool {
        environment["ZANRYO_DISABLE_CODEX"] == "1"
    }

    // MARK: セッション記録

    /// セッション記録の置き場所．環境変数 ZANRYO_CODEX_SESSIONS_DIR があればそれを使う（検証用）．
    /// 走査は `Codex.latestSessionActivity(in:)` で行い，更新時刻だけを見る．
    public static func sessionsDirectory(environment: [String: String], home: String) -> String {
        if let custom = environment["ZANRYO_CODEX_SESSIONS_DIR"], !custom.isEmpty { return custom }
        return (home as NSString).appendingPathComponent(".codex/sessions")
    }

    // MARK: 表示

    /// メニューバーに出す区画．枠が1つなら名前は "Cx"，2つ以上なら "C" に枠の短い名前を付ける（"C5h"，"C週"）．
    /// 一度も取得できていなければ Cx -- を出す．
    public static func menuBarSegments(_ state: CodexState?, now: Double) -> [MenuBarSegment] {
        guard let state, !state.windows.isEmpty else {
            return [MenuBarSegment(label: "Cx", value: "--", used: nil)]
        }
        let single = state.windows.count == 1
        return state.windows.map { item in
            let used = Display.usedPercent(item.window, now: now)
            return MenuBarSegment(
                label: single ? "Cx" : "C\(item.kind.shortName)",
                value: Display.menuBarValueText(used), used: used)
        }
    }

    // MARK: 通知

    /// いま出すべき通知を返す．
    /// - Parameter notified: 枠の種類ごとの，最後に通知した枠の `resetsAt`
    public static func pendingNotices(
        state: CodexState?, now: Double, enabled: Bool, notified: [CodexWindowKind: Double]
    ) -> [CodexNotice] {
        guard enabled, let state else { return [] }
        var seen: Set<CodexWindowKind> = []
        return state.windows.compactMap { item in
            let kind = item.kind
            guard seen.insert(kind).inserted,
                  let used = LowNotice.usedIfDue(item.window, now: now, lastNotified: notified[kind])
            else { return nil }
            let time = Display.remainingTimeText(resetsAt: item.window.resetsAt, now: now)
            return CodexNotice(
                kind: kind, resetsAt: item.window.resetsAt,
                title: "Codexの\(kind.name)の使用率が\(LowNotice.threshold)%を超えました",
                body: "使用率 \(Display.percentText(used))．リセットまで \(time)")
        }
    }

    private static func number(_ value: Any?) -> Double? {
        // 真偽値は NSNumber として数値に変換できてしまうため除く．
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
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
