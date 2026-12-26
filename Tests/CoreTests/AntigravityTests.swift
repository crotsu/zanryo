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
        #expect(!Antigravity.isDue(now: now + 299, lastStartedAt: now))
        #expect(Antigravity.isDue(now: now + 300, lastStartedAt: now))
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

    func script(_ dir: URL, _ body: String) throws -> String {
        let url = dir.appendingPathComponent("agy")
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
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
        let result = Antigravity.fetch(executable: agy, logFile: logFile)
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
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null") == .failure(.exitStatus(3)))
    }

    @Test func 読めない出力は失敗() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let agy = try script(dir, "echo 'Not signed in'\n")
        #expect(Antigravity.fetch(executable: agy, logFile: "/dev/null") == .failure(.unreadable))
        let notSuccess = try script(dir, #"echo '{"status":"ERROR","command":{"data":{"groups":[]}}}'"# + "\n")
        #expect(Antigravity.fetch(executable: notSuccess, logFile: "/dev/null") == .failure(.unreadable))
    }

    @Test func 起動できなければ失敗() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Antigravity.fetch(executable: dir.appendingPathComponent("missing").path, logFile: "/dev/null")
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
        let result = Antigravity.fetch(executable: agy, logFile: "/dev/null", timeout: 1)
        #expect(result == .failure(.timedOut))
        #expect(Date().timeIntervalSince(started) < 10)
        let pid = try #require(pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        // 子も終わっている（少し待つ）
        var alive = true
        for _ in 0..<50 where alive {
            alive = kill(pid, 0) == 0
            if alive { usleep(100_000) }
        }
        #expect(!alive)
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
