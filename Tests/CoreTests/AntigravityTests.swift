import Foundation
import Testing
@testable import ZanryoCore

/// `agy usage --json` の出力の見本（値と名前は作り物）．
enum AgySample {
    static func bucket(_ window: String, _ remaining: String?, reset: String? = nil) -> String {
        var fields = [#""id":"bucket-\#(window)""#, #""name":"Sample \#(window)""#, #""window":"\#(window)""#]
        if let remaining { fields.append(#""remaining_fraction":\#(remaining)"#) }
        if let reset { fields.append(#""reset_time":"\#(reset)""#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    static func group(_ name: String, _ buckets: [String]) -> String {
        #"{"name":"\#(name)","description":"sample","buckets":[\#(buckets.joined(separator: ","))]}"#
    }

    static func output(status: String = "SUCCESS", groups: [String]?) -> Data {
        let data = groups.map { #"{"description":"sample","groups":[\#($0.joined(separator: ","))]}"# } ?? #"{"description":"sample"}"#
        return Data(#"""
            {"conversation_id":"","status":"\#(status)","response":"table","duration_seconds":0,"num_turns":0,\#
            "usage":{"input_tokens":0,"output_tokens":0},"command":{"name":"usage","data":\#(data)}}
            """#.utf8)
    }

    /// 正常（2グループ．それぞれに週と5時間の枠）
    static let normal = output(groups: [
        group("Group A", [
            bucket("weekly", "0.81", reset: "2027-01-02T03:04:05Z"),
            bucket("5h", "0.05", reset: "2027-01-01T05:00:00Z"),
        ]),
        group("Group B", [bucket("weekly", "1"), bucket("5h", "1")]),
    ])
}

@Suite struct AntigravityParseTests {
    let now: Double = 1_797_000_000  // 2026-12-10 頃（見本のリセット時刻より前）

    @Test func 正常な出力から週の枠だけを読む() throws {
        let windows = try #require(Antigravity.parse(AgySample.normal))
        #expect(windows.count == 2)
        #expect(windows[0].groupName == "Group A")
        #expect(windows[0].remainingFraction == 0.81)
        #expect(windows[0].resetsAt == 1_798_859_045)  // 2027-01-02T03:04:05Z
        #expect(windows[0].usedPercent(now: now) == 19)
        #expect(windows[1].groupName == "Group B")
        #expect(windows[1].resetsAt == nil)
        #expect(windows[1].usedPercent(now: now) == 0)
    }

    @Test func 五時間の枠は使わない() throws {
        // 5時間の枠の使用率が高くても，週の枠だけが値になる
        let data = AgySample.output(groups: [
            AgySample.group("G", [AgySample.bucket("5h", "0", reset: "2027-01-01T05:00:00Z"), AgySample.bucket("weekly", "0.9")]),
        ])
        let windows = try #require(Antigravity.parse(data))
        #expect(windows.map(\.remainingFraction) == [0.9])
        let only5h = AgySample.output(groups: [AgySample.group("G", [AgySample.bucket("5h", "0")])])
        #expect(Antigravity.parse(only5h) == [])
        #expect(Antigravity.menuBarSegments(AntigravityState(windows: [], fetchedAt: now), now: now) == [])
    }

    @Test func 週の枠が1つだけ() throws {
        let data = AgySample.output(groups: [AgySample.group("Only", [AgySample.bucket("weekly", "0.4")])])
        let windows = try #require(Antigravity.parse(data))
        #expect(windows.count == 1)
        #expect(windows[0].usedPercent(now: now) == 60)
    }

    @Test func reset_timeが無い枠は未定() throws {
        let windows = try #require(Antigravity.parse(AgySample.output(groups: [
            AgySample.group("G", [AgySample.bucket("weekly", "0.5")]),
        ])))
        #expect(windows[0].resetsAt == nil)
        #expect(!windows[0].isReset(now: .greatestFiniteMagnitude))
        #expect(Antigravity.resetText(windows[0], now: now) == "リセット時刻 未定")
    }

    @Test func reset_timeは秒の小数があっても読み_読めなければ未定() throws {
        let windows = try #require(Antigravity.parse(AgySample.output(groups: [
            AgySample.group("G", [
                AgySample.bucket("weekly", "0.5", reset: "2027-01-02T03:04:05.250Z"),
                AgySample.bucket("weekly", "0.5", reset: "not a time"),
            ]),
        ])))
        #expect(windows[0].resetsAt == 1_798_859_045.25)
        #expect(windows[1].resetsAt == nil)
    }

    @Test(arguments: [
        ("1", 0), ("0", 100), ("1.2", 0), ("-0.1", 100), ("0.835", 17), ("0.125", 88), ("0.995", 1), ("0.9951", 0),
    ])
    func 使用率は0から100に収めて丸める(remaining: String, used: Int) throws {
        let data = AgySample.output(groups: [AgySample.group("G", [AgySample.bucket("weekly", remaining)])])
        let windows = try #require(Antigravity.parse(data))
        #expect(windows.first?.usedPercent(now: now) == used)
    }

    @Test(arguments: [#""0.5""#, "true", "null", "[0.5]"])
    func remaining_fractionが数でない枠は使わない(value: String) throws {
        let data = AgySample.output(groups: [
            AgySample.group("G", [AgySample.bucket("weekly", value), AgySample.bucket("weekly", "0.3")]),
        ])
        let windows = try #require(Antigravity.parse(data))
        #expect(windows.map(\.remainingFraction) == [0.3])
    }

    @Test func remaining_fractionが欠けた枠は使わない() throws {
        let data = AgySample.output(groups: [AgySample.group("G", [AgySample.bucket("weekly", nil)])])
        #expect(Antigravity.parse(data) == [])
    }

    @Test func statusがSUCCESSでなければ失敗() {
        #expect(Antigravity.parse(AgySample.output(status: "ERROR", groups: [])) == nil)
        let noStatus = Data(#"{"command":{"data":{"groups":[]}}}"#.utf8)
        #expect(Antigravity.parse(noStatus) == nil)
    }

    @Test func groupsが無い_配列でなければ失敗() {
        #expect(Antigravity.parse(AgySample.output(groups: nil)) == nil)
        let notArray = Data(#"{"status":"SUCCESS","command":{"data":{"groups":{}}}}"#.utf8)
        #expect(Antigravity.parse(notArray) == nil)
        let noCommand = Data(#"{"status":"SUCCESS"}"#.utf8)
        #expect(Antigravity.parse(noCommand) == nil)
    }

    @Test func JSONでない_空なら失敗() {
        #expect(Antigravity.parse(Data("table text".utf8)) == nil)
        #expect(Antigravity.parse(Data()) == nil)
        #expect(Antigravity.parse(Data("[1,2]".utf8)) == nil)
    }

    @Test func グループの名前やidでは選ばない() throws {
        // 名前が無いグループも，window が weekly なら使う．見出しは「グループ N」
        let data = AgySample.output(groups: [
            #"{"buckets":[\#(AgySample.bucket("weekly", "0.2"))]}"#,
            AgySample.group("", [AgySample.bucket("weekly", "0.7")]),
        ])
        let windows = try #require(Antigravity.parse(data))
        #expect(windows.map(\.groupName) == [nil, ""])
        #expect(Antigravity.groupTitle(windows[0], index: 0) == "グループ 1")
        #expect(Antigravity.groupTitle(windows[1], index: 1) == "グループ 2")
        #expect(Antigravity.groupTitle(AntigravityWindow(groupName: "Group A", remainingFraction: 1, resetsAt: nil), index: 0) == "Group A")
    }

    @Test func メニューバーの値は使用率が最も高い枠() throws {
        let data = AgySample.output(groups: [
            AgySample.group("A", [AgySample.bucket("weekly", "0.81")]),
            AgySample.group("B", [AgySample.bucket("weekly", "0.2")]),
            AgySample.group("C", [AgySample.bucket("weekly", "0.5")]),
        ])
        let state = AntigravityState(windows: try #require(Antigravity.parse(data)), fetchedAt: now)
        #expect(Antigravity.highest(state, now: now)?.groupName == "B")
        let segments = Antigravity.menuBarSegments(state, now: now)
        #expect(segments == [MenuBarSegment(label: "Ag", value: "80", used: 80)])
        #expect(segments.first?.color == .red)
        #expect(Antigravity.menuBarSegments(nil, now: now) == [])
    }

    @Test func 使用率が同じ枠が並んだら先のものを選ぶ() {
        let state = AntigravityState(
            windows: [
                AntigravityWindow(groupName: "A", remainingFraction: 0.5, resetsAt: nil),
                AntigravityWindow(groupName: "B", remainingFraction: 0.3, resetsAt: nil),
                AntigravityWindow(groupName: "C", remainingFraction: 0.3, resetsAt: nil),
                AntigravityWindow(groupName: "D", remainingFraction: 0.301, resetsAt: nil),  // 丸めると同じ70
            ],
            fetchedAt: now)
        #expect(Antigravity.highest(state, now: now)?.groupName == "B")
    }

    @Test func 色はほかの区画と同じ規則() {
        for (remaining, color) in [(0.5, GaugeColor.green), (0.49, .yellow), (0.25, .yellow), (0.24, .red)] {
            let state = AntigravityState(
                windows: [AntigravityWindow(groupName: "G", remainingFraction: remaining, resetsAt: nil)], fetchedAt: now)
            #expect(Antigravity.menuBarSegments(state, now: now).first?.color == color)
        }
    }

    @Test func リセット時刻を過ぎた枠は0() {
        let window = AntigravityWindow(groupName: "G", remainingFraction: 0.1, resetsAt: now - 1)
        #expect(window.usedPercent(now: now) == 0)
        #expect(Antigravity.resetText(window, now: now) == "リセット済み")
        let state = AntigravityState(
            windows: [window, AntigravityWindow(groupName: "H", remainingFraction: 0.7, resetsAt: now + 100)], fetchedAt: now)
        #expect(Antigravity.menuBarSegments(state, now: now).first?.value == "30")
    }

    @Test func パネルのリセット時刻の文() {
        let utc = TimeZone(identifier: "UTC")!
        let window = AntigravityWindow(groupName: "G", remainingFraction: 0.5, resetsAt: now + 86400 * 2 + 3600)
        #expect(Antigravity.resetText(window, now: now, timeZone: utc)
            == "リセットまで 2d01h（\(Display.dateTimeText(now + 86400 * 2 + 3600, timeZone: utc))）")
    }
}

@Suite struct AntigravityStatusTests {
    let now: Double = 1_797_000_000
    let utc = TimeZone(identifier: "UTC")!

    @Test func 失敗しても前の値を残す() {
        var status = AntigravityStatus()
        #expect(Antigravity.statusText(status) == "取得しています")
        let windows = [AntigravityWindow(groupName: "G", remainingFraction: 0.6, resetsAt: nil)]
        status.apply(.success(windows), at: now)
        #expect(status.state == AntigravityState(windows: windows, fetchedAt: now))
        #expect(Antigravity.statusText(status) == nil)

        status.apply(.failure(.timedOut), at: now + 300)
        #expect(status.state?.windows == windows)  // 前の値を出し続ける
        #expect(status.state?.fetchedAt == now)
        #expect(Antigravity.statusText(status, timeZone: utc)
            == "取得に失敗しました \(Display.timeText(now + 300, timeZone: utc))（時間切れ）")
        #expect(Antigravity.menuBarSegments(status.state, now: now + 300).map(\.text) == ["Ag 40"])

        status.apply(.success([]), at: now + 600)
        #expect(status.failure == nil)
        #expect(Antigravity.statusText(status) == "週の枠がありません")
    }

    @Test func 一度も取れていなければ区画を出さない() {
        var status = AntigravityStatus()
        status.apply(.failure(.unreadable), at: now)
        #expect(status.state == nil)
        #expect(Antigravity.menuBarSegments(status.state, now: now) == [])
        #expect(Antigravity.statusText(status)?.hasPrefix("取得に失敗しました") == true)
    }

    @Test func 見つからない() {
        let status = AntigravityStatus(executableMissing: true)
        #expect(Antigravity.statusText(status) == "agy が見つかりません")
    }

    @Test func 失敗の理由は短い文だけ() {
        #expect(AntigravityFailure.launchFailed.reason == "起動できませんでした")
        #expect(AntigravityFailure.timedOut.reason == "時間切れ")
        #expect(AntigravityFailure.exitStatus(1).reason == "終了コード 1")
        #expect(AntigravityFailure.unreadable.reason.hasPrefix("応答を読めませんでした"))
    }

    @Test func 契機は起動時と5分ごと() {
        #expect(Antigravity.isDue(now: now, lastStartedAt: nil))
        #expect(!Antigravity.isDue(now: now + 294, lastStartedAt: now))
        // 1分ごとの刻みが少し早く進んでも，5分の期限を1回分逃さない（5秒の余裕）
        #expect(Antigravity.isDue(now: now + 299.99, lastStartedAt: now))
        #expect(Antigravity.isDue(now: now + 295, lastStartedAt: now))
        #expect(Antigravity.isDue(now: now + 300, lastStartedAt: now))
        #expect(Antigravity.dueTolerance == 5)
        #expect(Antigravity.minimumInterval == 300)
        #expect(Antigravity.timeout == 30)
    }

    @Test func 止める環境変数() {
        #expect(Antigravity.isDisabled(environment: ["ZANRYO_DISABLE_ANTIGRAVITY": "1"]))
        #expect(!Antigravity.isDisabled(environment: ["ZANRYO_DISABLE_ANTIGRAVITY": "0"]))
        #expect(!Antigravity.isDisabled(environment: [:]))
    }
}

@Suite struct AntigravityNoticeTests {
    let now: Double = 1_797_000_000

    func state(_ windows: [AntigravityWindow]) -> AntigravityState { AntigravityState(windows: windows, fetchedAt: now) }

    @Test func 週の枠が80パーセント以上で通知する() {
        let s = state([
            AntigravityWindow(groupName: "A", remainingFraction: 0.2, resetsAt: now + 86400),
            AntigravityWindow(groupName: "B", remainingFraction: 0.21, resetsAt: now + 86400),
        ])
        let notices = Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: [:])
        #expect(notices.map(\.key) == ["A"])
        #expect(notices.first?.title == "Antigravityの週枠（A）の使用率が80%を超えました")
        #expect(notices.first?.body == "使用率 80%．リセットまで 1d00h")
        #expect(notices.first?.resetsAt == now + 86400)
    }

    @Test func 同じ枠では1回だけ_切り替えがオフなら出さない() {
        let s = state([AntigravityWindow(groupName: "A", remainingFraction: 0.1, resetsAt: now + 86400)])
        #expect(Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: ["A": now + 86400 - 30]).isEmpty)
        #expect(Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: ["A": now - 600_000]).count == 1)
        #expect(Antigravity.pendingNotices(state: s, now: now, enabled: false, notified: [:]).isEmpty)
        #expect(Antigravity.pendingNotices(state: nil, now: now, enabled: true, notified: [:]).isEmpty)
    }

    @Test func 名前の無いグループが2つあっても危ない枠を見落とさない() {
        let s = state([
            AntigravityWindow(groupName: nil, remainingFraction: 0.9, resetsAt: now + 86400),
            AntigravityWindow(groupName: nil, remainingFraction: 0.05, resetsAt: now + 86400),
        ])
        #expect(Antigravity.menuBarSegments(s, now: now).first?.value == "95")
        let notices = Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: [:])
        #expect(notices.map(\.key) == ["#2"])
        #expect(notices.first?.title == "Antigravityの週枠の使用率が80%を超えました")
        // 1つ目がリセット時刻なしでも同じ
        let noReset = state([
            AntigravityWindow(groupName: nil, remainingFraction: 0, resetsAt: nil),
            AntigravityWindow(groupName: nil, remainingFraction: 0.05, resetsAt: now + 86400),
        ])
        #expect(Antigravity.pendingNotices(state: noReset, now: now, enabled: true, notified: [:]).map(\.key) == ["#2"])
        // 空の名前も名前が無いのと同じ
        let empty = state([
            AntigravityWindow(groupName: "", remainingFraction: 0.9, resetsAt: now + 86400),
            AntigravityWindow(groupName: "", remainingFraction: 0.1, resetsAt: now + 86400),
        ])
        #expect(Antigravity.pendingNotices(state: empty, now: now, enabled: true, notified: [:]).map(\.key) == ["#2"])
    }

    @Test func 同じ名前のグループが2つでも危ない枠を見落とさない() {
        let s = state([
            AntigravityWindow(groupName: "G", remainingFraction: 0.9, resetsAt: now + 86400),
            AntigravityWindow(groupName: "G", remainingFraction: 0.05, resetsAt: now + 86400),
            AntigravityWindow(groupName: "H", remainingFraction: 0.1, resetsAt: now + 86400),
        ])
        #expect(Antigravity.noticeKeys(s) == ["G#1", "G#2", "H"])
        let notices = Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: [:])
        #expect(notices.map(\.key) == ["G#2", "H"])
        #expect(notices.first?.title == "Antigravityの週枠（G）の使用率が80%を超えました")
        // 通知済みの記録はキーごとに別（G#2 を通知済みでも H は出す．G#1 の記録は G#2 に効かない）
        let after = Antigravity.pendingNotices(
            state: s, now: now, enabled: true, notified: ["G#1": now + 86400, "G#2": now + 86400])
        #expect(after.map(\.key) == ["H"])
    }

    @Test func 一つのグループに週の枠が2つでも危ない枠を見落とさない() throws {
        // 1つのグループの buckets に weekly が2つある出力
        let data = AgySample.output(groups: [
            AgySample.group("G", [
                AgySample.bucket("weekly", "0.9", reset: "2027-01-02T03:04:05Z"),
                AgySample.bucket("weekly", "0.05", reset: "2027-01-03T03:04:05Z"),
            ]),
        ])
        let s = state(try #require(Antigravity.parse(data)))
        #expect(Antigravity.noticeKeys(s) == ["G#1", "G#2"])
        let notices = Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: [:])
        #expect(notices.map(\.key) == ["G#2"])
        #expect(notices.first?.resetsAt == 1_798_945_445)
    }

    @Test func キーは名前が1つの枠だけにあれば名前そのもの() {
        let s = state([
            AntigravityWindow(groupName: "A", remainingFraction: 0.5, resetsAt: nil),
            AntigravityWindow(groupName: nil, remainingFraction: 0.5, resetsAt: nil),
            AntigravityWindow(groupName: "B", remainingFraction: 0.5, resetsAt: nil),
        ])
        #expect(Antigravity.noticeKeys(s) == ["A", "#2", "B"])
        #expect(Antigravity.noticeKeys(nil) == [])
    }

    @Test func リセット時刻が未定_過ぎた枠では通知しない() {
        let s = state([
            AntigravityWindow(groupName: "A", remainingFraction: 0, resetsAt: nil),
            AntigravityWindow(groupName: "B", remainingFraction: 0, resetsAt: now - 1),
        ])
        #expect(Antigravity.pendingNotices(state: s, now: now, enabled: true, notified: [:]).isEmpty)
    }
}

/// agy の実行（偽の agy を一時ディレクトリに置いて動かす）．
@Suite(.serialized) struct AntigravityRunTests {
    func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zanryo-agy-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// テストごとの一時フォルダ（アプリが本番で使う一時フォルダの代わり．同時に動かしても互いに影響しない）
    func tmp(_ dir: URL) -> URL {
        let url = dir.appendingPathComponent("tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func script(_ dir: URL, _ body: String) throws -> String {
        let url = dir.appendingPathComponent("agy")
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    // 待つ上限．Mac がとても重いときでも足りるよう長めにする．確かめるのは時間ではなく出来事で，
    // 上限は「起きないこと」を見分けるためだけに使う（ふだんはすぐ起きるので，テストは長くならない）．
    static let patience: TimeInterval = 30

    /// 条件が成り立つまで待つ．上限までに成り立てば true．
    func waitUntil(_ condition: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(Self.patience)
        while !condition() {
            if Date() > limit { return false }
            usleep(20_000)
        }
        return true
    }

    /// プロセスが止まっている（SIGSTOP などで）か．
    func isStopped(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        return Int32(info.kp_proc.p_stat) == SSTOP
    }

    @Test func 引数は記録の行き先をサブコマンドの前に置く() throws {
        #expect(Antigravity.arguments(logFile: "/tmp/x.log") == ["--log-file", "/tmp/x.log", "usage", "--json"])
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let argsFile = dir.appendingPathComponent("args").path
        let output = dir.appendingPathComponent("output.json")
        try AgySample.normal.write(to: output)
        // 引数を1行ずつ記録し，決まった JSON を返す．標準エラーにも書く（読まれないこと）
        let agy = try script(dir, """
            for a in "$@"; do echo "$a"; done > '\(argsFile)'
            echo "secret detail" >&2
            cat '\(output.path)'
            """)
        let logFile = dir.appendingPathComponent("agy.log").path
        let result = Antigravity.fetch(executable: agy, logFile: logFile, temporaryDirectory: tmp(dir))
        #expect(try result.get().count == 2)
        let args = try String(contentsOfFile: argsFile, encoding: .utf8)
        #expect(args == "--log-file\n\(logFile)\nusage\n--json\n")
    }

    @Test func 終了コードが0でなければ失敗() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("output.json")
        try AgySample.normal.write(to: output)
        let agy = try script(dir, "cat '\(output.path)'\nexit 3\n")
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null", temporaryDirectory: tmp(dir)) == .failure(.exitStatus(3)))
    }

    @Test func 読めない出力は失敗() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let agy = try script(dir, "echo 'Not signed in'\n")
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null", temporaryDirectory: tmp(dir)) == .failure(.unreadable))
        let notSuccess = try script(dir, #"echo '{"status":"ERROR","command":{"data":{"groups":[]}}}'"# + "\n")
        #expect(Antigravity.fetch(executable: notSuccess, logFile: "/dev/null", temporaryDirectory: tmp(dir)) == .failure(.unreadable))
    }

    @Test func 起動できなければ失敗() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Antigravity.fetch(executable: dir.appendingPathComponent("missing").path, logFile: "/dev/null", temporaryDirectory: tmp(dir))
            == .failure(.launchFailed))
    }

    @Test func 時間切れで打ち切り_子のプロセスも終わらせる() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid").path
        // 子を起こしてから，終了の合図を無視して待ち続ける
        let agy = try script(dir, """
            trap '' TERM
            sleep 60 &
            echo $! > '\(pidFile)'
            while true; do sleep 1; done
            """)
        let started = Date()
        let result = Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 1, temporaryDirectory: tmp(dir))
        #expect(result == .failure(.timedOut))
        // 子の sleep 60 が終わるのを待たない（打ち切りは1秒後の SIGTERM と，その2秒後の SIGKILL．重いときの遅れを見込む）
        #expect(Date().timeIntervalSince(started) < 45)
        let pid = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        // 子も終わっている
        #expect(waitGone(pid))
    }

    @Test func 本体がSIGTERMで終わっても子は残さない() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid").path
        let marker = dir.appendingPathComponent("term").path
        // 子は TERM を無視して残る．本体は TERM を受けたら印を書いて終わる
        let agy = try script(dir, """
            (trap '' TERM; exec sleep 60) &
            echo $! > '\(pidFile)'
            trap 'echo term > "\(marker)"; exit 0' TERM
            while true; do sleep 1; done
            """)
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 1, temporaryDirectory: tmp(dir)) == .failure(.timedOut))
        // 本体は SIGTERM で終わった（SIGKILL で終わったなら印は無い）．時間ではなく印で確かめる
        #expect(FileManager.default.fileExists(atPath: marker))
        let pid = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(waitGone(pid))
    }

    /// プロセスが無くなるまで待つ．無くなれば true．
    func waitGone(_ pid: pid_t) -> Bool {
        waitUntil { kill(pid, 0) != 0 }
    }

    @Test func 止めると待たずにグループごと終わり一時ファイルも消える() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid").path
        let agy = try script(dir, """
            trap '' TERM
            sleep 60 &
            echo $! > '\(pidFile)'
            echo partial
            while true; do sleep 1; done
            """)
        let process = AntigravityProcess()
        let outputs = { () -> [String] in
            ((try? FileManager.default.contentsOfDirectory(atPath: tmp(dir).path)) ?? [])
                .filter { $0.hasPrefix("zanryo-agy-") }
        }
        let before = Set(outputs())
        let done = DispatchSemaphore(value: 0)
        let result = ResultBox()
        Thread {
            result.value = Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 30, process: process, temporaryDirectory: tmp(dir))
            done.signal()
        }.start()
        // 子が起きるまで待つ
        #expect(waitUntil { FileManager.default.fileExists(atPath: pidFile) })
        let pid = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(Set(outputs()).subtracting(before).count == 1)  // 一時的な出力ファイルがある
        let started = Date()
        process.cancel()
        #expect(Set(outputs()).subtracting(before).isEmpty)  // 止めたらすぐ消える
        // 時間切れ（30秒）を待たずに戻る．戻らないときにテストが止まらないよう，待つ時間に上限を付ける
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(result.value == .failure(.cancelled))
        #expect(waitGone(pid))
        // 止めた持ち手では，もう起動しない
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null", process: process, temporaryDirectory: tmp(dir)) == .failure(.cancelled))
        process.cancel()  // 何度呼んでもよい
    }

    final class ResultBox: @unchecked Sendable {
        var value: Result<[AntigravityWindow], AntigravityFailure>?
    }

    @Test(arguments: ["STOP", "TSTP", "TTIN"])
    func 止まったagyでも時間切れで打ち切る(signal: String) throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let agy = try script(dir, "kill -\(signal) $$\n")
        let result = RunBox()
        let done = DispatchSemaphore(value: 0)
        Thread {
            result.value = Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 1, temporaryDirectory: tmp(dir))
            done.signal()
        }.start()
        // 固まらずに戻り，時間切れになる．戻らないときにテスト全体が止まらないよう，待つ時間に上限を付ける
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(result.value == .failure(.timedOut))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: tmp(dir).path))?.isEmpty == true)
    }

    @Test func 止まったagyにも打ち切りのSIGTERMが届く() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("term").path
        // TERM を受けたら印を書いて終わる．自分で止まり，SIGCONT が来るまで TERM を処理できない
        let agy = try script(dir, """
            trap 'echo term > "\(marker)"; exit 0' TERM
            kill -STOP $$
            while true; do sleep 1; done
            """)
        // 戻らない（固まる）ときにテスト全体が止まらないよう，別のスレッドで動かし，待つ時間に上限を付ける
        let result = RunBox()
        let done = DispatchSemaphore(value: 0)
        Thread {
            result.value = Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 1, temporaryDirectory: tmp(dir))
            done.signal()
        }.start()
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(result.value == .failure(.timedOut))
        // SIGCONT で再開して SIGTERM を受けた（止まったまま SIGKILL で終わったなら印は無い）．時間ではなく印で確かめる
        #expect(FileManager.default.fileExists(atPath: marker))
    }

    @Test(arguments: ["STOP", "TSTP", "TTIN"])
    func 止まったagyでも止めると待たずに終わる(signal: String) throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("agy.pid").path
        let agy = try script(dir, "echo $$ > '\(pidFile)'\nkill -\(signal) $$\n")
        let process = AntigravityProcess()
        let result = RunBox()
        let done = DispatchSemaphore(value: 0)
        Thread {
            result.value = Antigravity.fetch(
                executable: agy, logFile: "/dev/null", timeout: 30, process: process, temporaryDirectory: tmp(dir))
            done.signal()
        }.start()
        #expect(waitUntil { FileManager.default.fileExists(atPath: pidFile) })
        let pid = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(waitUntil { isStopped(pid) })  // 止まるまで待つ（時間ではなくプロセスの状態で）
        // 止めるのも，別のスレッドから呼んで戻ること
        let cancelled = DispatchSemaphore(value: 0)
        let started = Date()
        Thread {
            process.cancel()
            cancelled.signal()
        }.start()
        #expect(cancelled.wait(timeout: .now() + 60) == .success)
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(Date().timeIntervalSince(started) < 20)  // 時間切れ（30秒）を待たない．重いときの遅れを見込む
        #expect(result.value == .failure(.cancelled))
        #expect(waitGone(pid))
    }

    final class RunBox: @unchecked Sendable {
        var value: Result<[AntigravityWindow], AntigravityFailure>?
    }

    @Test func 標準入力は空でPATHを補う() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let info = dir.appendingPathComponent("info").path
        let output = dir.appendingPathComponent("output.json")
        try AgySample.normal.write(to: output)
        // 標準入力が /dev/null と同じ装置か，PATH は何かを書き，標準入力を読み切ってから応答する
        let agy = try script(dir, """
            if [ "$(stat -L -f %r /dev/stdin)" = "$(stat -L -f %r /dev/null)" ]; then echo null; else echo other; fi > '\(info)'
            echo "$PATH" >> '\(info)'
            cat > /dev/null
            cat '\(output.path)'
            """)
        let result = Antigravity.fetch(executable: agy, logFile: "/dev/null", environment: ["PATH": "/custom/bin"], timeout: 60, temporaryDirectory: tmp(dir))
        #expect(try result.get().count == 2)
        let lines = try String(contentsOfFile: info, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.first == "null")
        #expect(lines.last == "\(dir.path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/custom/bin")
    }

    @Test func 探し方() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let agy = try script(dir, "exit 0\n")
        let home = "/Users/someone"
        let exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
        #expect(Antigravity.candidatePaths(environment: [:], home: home)
            == ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", "/Users/someone/.local/bin/agy"])
        #expect(Antigravity.candidatePaths(
            environment: ["ZANRYO_AGY_PATH": "/x/agy", "PATH": "/usr/local/bin:relative:/y"], home: home)
            == ["/x/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy", "/Users/someone/.local/bin/agy", "/y/agy"])
        // 環境変数で指定した偽の agy
        #expect(Antigravity.agyPath(
            environment: ["ZANRYO_AGY_PATH": agy], home: home, isExecutable: exists) == agy)
        // PATH にある偽の agy（既定の候補に無いとき）
        let fake: (String) -> Bool = { $0 == agy || ($0.hasPrefix(dir.path) && exists($0)) }
        #expect(Antigravity.agyPath(environment: ["PATH": "/nowhere:\(dir.path)"], home: home, isExecutable: fake) == agy)
        // ~/.local/bin にある偽の agy（GUI のアプリの PATH には入らない場所）
        let fakeHome = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: fakeHome) }
        let bin = fakeHome.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let local = try script(bin, "exit 0\n")
        let onlyFake: (String) -> Bool = { $0.hasPrefix(fakeHome.path) && exists($0) }
        #expect(Antigravity.agyPath(
            environment: ["PATH": "/usr/bin:/bin"], home: fakeHome.path, isExecutable: onlyFake) == local)
        #expect(Antigravity.agyPath(environment: [:], home: home, isExecutable: { _ in false }) == nil)
    }
}

/// いつ agy を動かすかの判定．
@Suite struct AntigravityScheduleTests {
    /// `#expect` の中で呼べるよう，判定を参照型に包む
    final class ScheduleBox {
        var value = AntigravitySchedule()
        var fetching: Bool { value.fetching }
        @discardableResult
        func setEnabled(_ enabled: Bool, locate: () -> String?) -> Bool { value.setEnabled(enabled, locate: locate) }
        func begin(now: Double) -> (executable: String, generation: Int)? { value.begin(now: now) }
        func finish(generation: Int) -> Bool { value.finish(generation: generation) }
    }

    let now: Double = 1_797_000_000

    @Test func チェックが外れていれば動かさず探しもしない() {
        let schedule = ScheduleBox()
        #expect(schedule.begin(now: now) == nil)  // 起動前（何も設定していない）
        var located = 0
        schedule.setEnabled(false) { located += 1; return "/x/agy" }
        #expect(located == 0)
        #expect(schedule.begin(now: now) == nil)
        #expect(schedule.begin(now: now + 3600) == nil)
    }

    @Test func チェックを入れるとすぐ1回取り_その後は5分ごと() throws {
        let schedule = ScheduleBox()
        #expect(schedule.setEnabled(true) { "/x/agy" })
        let first = try #require(schedule.begin(now: now))
        #expect(first.executable == "/x/agy")
        #expect(schedule.finish(generation: first.generation))
        #expect(schedule.begin(now: now + 60) == nil)
        #expect(schedule.begin(now: now + 240) == nil)
        // 1分ごとの刻みが少し早く進んでも，5回目の刻みで取る
        #expect(schedule.begin(now: now + 299.99) != nil)
    }

    @Test func 取得の最中は2つ目を始めない() throws {
        let schedule = ScheduleBox()
        schedule.setEnabled(true) { "/x/agy" }
        let first = try #require(schedule.begin(now: now))
        #expect(schedule.fetching)
        #expect(schedule.begin(now: now + 600) == nil)
        #expect(schedule.finish(generation: first.generation))
        #expect(!schedule.fetching)
        #expect(schedule.begin(now: now + 600) != nil)
    }

    @Test func 見つからなければ動かさず_チェックを入れ直すと探し直す() throws {
        let schedule = ScheduleBox()
        var located = 0
        var found: String?
        #expect(!schedule.setEnabled(true) { located += 1; return found })
        #expect(located == 1)
        #expect(schedule.begin(now: now) == nil)
        // 1分ごとの判定では探し直さない
        #expect(schedule.begin(now: now + 600) == nil)
        #expect(located == 1)
        // 外して入れ直すと探し直し，すぐ取る
        found = "/y/agy"
        schedule.setEnabled(false) { located += 1; return found }
        #expect(located == 1)
        #expect(schedule.setEnabled(true) { located += 1; return found })
        #expect(located == 2)
        #expect(try #require(schedule.begin(now: now + 601)).executable == "/y/agy")
    }

    @Test func チェックを切り替える前に始めた取得の結果は捨てる() throws {
        let schedule = ScheduleBox()
        schedule.setEnabled(true) { "/x/agy" }
        let first = try #require(schedule.begin(now: now))
        // 取得の最中に外した
        schedule.setEnabled(false) { "/x/agy" }
        #expect(!schedule.finish(generation: first.generation))
        #expect(schedule.begin(now: now + 10) == nil)
        // 取得の最中に外して入れ直した: 結果は捨て，終わった後にすぐ取り直す
        schedule.setEnabled(true) { "/x/agy" }
        let second = try #require(schedule.begin(now: now + 20))
        schedule.setEnabled(false) { "/x/agy" }
        schedule.setEnabled(true) { "/x/agy" }
        #expect(schedule.begin(now: now + 30) == nil)  // まだ動いている
        #expect(!schedule.finish(generation: second.generation))
        let third = try #require(schedule.begin(now: now + 31))
        #expect(schedule.finish(generation: third.generation))
    }
}
