import Foundation
import Testing
@testable import ZanryoCore

/// `account/rateLimits/read` の応答（2026-12-13 実測の形．使う部分以外は省略し，アカウントに結びつく値は入れていない．planType は架空の値）
private let measuredResponse = #"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":2,"windowDurationMins":10080,"resetsAt":1797693171},"secondary":null,"planType":"plus"}}}"#

/// primary が5時間枠，secondary が週枠の契約を想定した応答
private let twoWindowResponse = #"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1797160000},"secondary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1797693171},"planType":"plus"}}}"#

private let initializeResponse = #"{"id":1,"result":{"userAgent":"codex/0.0.0","platformFamily":"unix"}}"#
private let notificationLine = #"{"method":"account/updated","params":{"reason":"workspaceRoutingReady"}}"#

private func parse(_ text: String) -> [CodexWindow]? {
    Codex.parse(Data(text.utf8))
}

private let now: Double = 1_797_150_000

private func codexWindow(_ used: Double, _ resetsIn: Double, minutes: Double) -> CodexWindow {
    CodexWindow(usedPercentage: used, resetsAt: now + resetsIn, durationMinutes: minutes)
}

// MARK: 応答の読み取り

@Suite struct CodexParseTests {
    @Test func 実測の応答からprimaryだけを読む() {
        let windows = parse(measuredResponse)
        #expect(windows == [CodexWindow(usedPercentage: 2, resetsAt: 1_797_693_171, durationMinutes: 10080)])
    }

    @Test func primaryとsecondaryの両方を順に読む() {
        let windows = parse(twoWindowResponse)
        #expect(windows == [
            CodexWindow(usedPercentage: 12, resetsAt: 1_797_160_000, durationMinutes: 300),
            CodexWindow(usedPercentage: 3, resetsAt: 1_797_693_171, durationMinutes: 10080),
        ])
    }

    @Test func 通知の行や他のidの応答が前後に混ざっていても読む() {
        let output = """
            \(initializeResponse)
            \(notificationLine)
            {"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":99,"windowDurationMins":300,"resetsAt":1}}}}
            \(measuredResponse)
            \(notificationLine)

            """
        #expect(parse(output) == [CodexWindow(usedPercentage: 2, resetsAt: 1_797_693_171, durationMinutes: 10080)])
    }

    @Test func idが2でもmethodがある行は応答として扱わない() {
        // サーバーからの要求（id と method の両方がある）を応答と取り違えない
        let request = #"{"id":2,"method":"some/request","params":{}}"#
        #expect(!Codex.isResponse(line: Data(request.utf8)))
        #expect(parse("\(request)\n\(measuredResponse)\n")?.count == 1)
        #expect(Codex.isResponse(line: Data(measuredResponse.utf8)))
        #expect(!Codex.isResponse(line: Data(initializeResponse.utf8)))
        #expect(!Codex.isResponse(line: Data(notificationLine.utf8)))
        #expect(!Codex.isResponse(line: Data(#"{"id":"2","result":{}}"#.utf8)))
        #expect(!Codex.isResponse(line: Data(#"{"id":true,"result":{}}"#.utf8)))
    }

    @Test func 壊れた行は無視する() {
        let output = """
            {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":50,
            not json
            \(measuredResponse)

            """
        #expect(parse(output)?.first?.window.usedPercentage == 2)
        #expect(parse("") == nil)
        #expect(parse("\n\n") == nil)
        #expect(parse("not json") == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":50,"#) == nil)
    }

    @Test func errorの応答は読めない() {
        let error = #"{"id":2,"error":{"code":-32600,"message":"usage unavailable","data":{"reason":"usageUnavailable"}}}"#
        #expect(parse(error) == nil)
        #expect(Codex.isResponse(line: Data(error.utf8)))
        // error の後に別の行があっても，応答は最初の id 2 の行で決まる
        #expect(parse("\(error)\n\(measuredResponse)\n") == nil)
    }

    @Test func rateLimitsや枠が無い応答は読めない() {
        #expect(parse(#"{"id":2,"result":{}}"#) == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":null}}"#) == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#) == nil)
        #expect(parse(initializeResponse) == nil)
    }

    @Test func 項目が欠けた枠や型が合わない枠は読まない() {
        // resetsAt や windowDurationMins が null の枠は無視する
        let partial = parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":null,"resetsAt":100},"secondary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":200}}}}"#)
        #expect(partial == [CodexWindow(usedPercentage: 20, resetsAt: 200, durationMinutes: 10080)])
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":null}}}}"#) == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":"10","windowDurationMins":300,"resetsAt":100}}}}"#) == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":true,"windowDurationMins":300,"resetsAt":100}}}}"#) == nil)
        #expect(parse(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":0,"resetsAt":100}}}}"#) == nil)
    }

    @Test func 要求は3行でモデルを呼ばない() {
        let lines = Codex.request.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(Codex.request.hasSuffix("\n"))
        #expect(lines[0].contains(#""method":"initialize""#))
        #expect(lines[1] == #"{"method":"initialized"}"#)
        #expect(lines[2] == #"{"id":2,"method":"account/rateLimits/read"}"#)
        #expect(Codex.arguments == ["app-server"])
        #expect(Codex.timeout == 15)
    }
}

// MARK: 枠の種類とラベル

@Suite struct CodexWindowKindTests {
    @Test func 枠の長さで種類を判定する() {
        #expect(CodexWindowKind(durationMinutes: 300) == .fiveHour)
        #expect(CodexWindowKind(durationMinutes: 299) == .fiveHour)
        #expect(CodexWindowKind(durationMinutes: 270) == .fiveHour)
        #expect(CodexWindowKind(durationMinutes: 330) == .fiveHour)
        #expect(CodexWindowKind(durationMinutes: 10080) == .week)
        // それ以外は時間数や日数で表す
        #expect(CodexWindowKind(durationMinutes: 269) == .hours(4))
        #expect(CodexWindowKind(durationMinutes: 331) == .hours(6))
        #expect(CodexWindowKind(durationMinutes: 180) == .hours(3))
        #expect(CodexWindowKind(durationMinutes: 20) == .hours(1))
        #expect(CodexWindowKind(durationMinutes: 1439) == .hours(24))
        #expect(CodexWindowKind(durationMinutes: 1440) == .days(1))
        #expect(CodexWindowKind(durationMinutes: 2880) == .days(2))
        #expect(CodexWindowKind(durationMinutes: 43200) == .days(30))
    }

    @Test func 種類ごとの名前() {
        #expect(CodexWindowKind.fiveHour.shortName == "5h")
        #expect(CodexWindowKind.week.shortName == "週")
        #expect(CodexWindowKind.hours(3).shortName == "3h")
        #expect(CodexWindowKind.days(30).shortName == "30d")
        #expect(CodexWindowKind.fiveHour.name == "5時間枠")
        #expect(CodexWindowKind.week.name == "週枠")
        #expect(CodexWindowKind.hours(3).name == "3時間枠")
        #expect(CodexWindowKind.days(30).name == "30日枠")
        // 1日以上の枠はリセット時刻を日付つきで出す
        #expect(!CodexWindowKind.fiveHour.showsDate)
        #expect(!CodexWindowKind.hours(3).showsDate)
        #expect(CodexWindowKind.week.showsDate)
        #expect(CodexWindowKind.days(2).showsDate)
    }

    @Test func 通知済みの記録のキーは種類ごとに違う() {
        let keys = [CodexWindowKind.fiveHour, .week, .hours(3), .days(3)].map(\.key)
        #expect(keys == ["fiveHour", "week", "hours3", "days3"])
        #expect(Set(keys).count == keys.count)
    }
}

@Suite struct CodexMenuBarTests {
    @Test func 初回取得前もメニューを開ける() {
        let segments = Codex.menuBarSegments(nil, now: now)
        #expect(segments.map(\.text) == ["Cx --"])
        #expect(segments.first?.color == nil)
    }

    @Test func 枠が1つならラベルはCx() {
        let state = CodexState(windows: [codexWindow(2, 500_000, minutes: 10080)], fetchedAt: now)
        let segments = Codex.menuBarSegments(state, now: now)
        #expect(segments.map(\.text) == ["Cx 2"])
        #expect(segments.first?.color == .green)
        // 5時間枠だけの場合も同じ
        let five = CodexState(windows: [codexWindow(60, 6000, minutes: 300)], fetchedAt: now)
        #expect(Codex.menuBarSegments(five, now: now).map(\.text) == ["Cx 60"])
    }

    @Test func 枠が2つなら枠の長さで区別できるラベル() {
        let state = CodexState(
            windows: [codexWindow(12, 6000, minutes: 300), codexWindow(3, 500_000, minutes: 10080)],
            fetchedAt: now)
        #expect(Codex.menuBarSegments(state, now: now).map(\.text) == ["C5h 12", "C週 3"])
        let other = CodexState(
            windows: [codexWindow(80, 6000, minutes: 180), codexWindow(51, 500_000, minutes: 43200)],
            fetchedAt: now)
        let segments = Codex.menuBarSegments(other, now: now)
        #expect(segments.map(\.text) == ["C3h 80", "C30d 51"])
        #expect(segments.map(\.color) == [.red, .yellow])
    }

    @Test func リセット時刻を過ぎた枠は使用率0() {
        let state = CodexState(windows: [codexWindow(90, -1, minutes: 10080)], fetchedAt: now - 1000)
        let segments = Codex.menuBarSegments(state, now: now)
        #expect(segments.map(\.text) == ["Cx 0"])
        #expect(segments.first?.fillFraction == 0)
    }

    @Test func 週枠には既存と同じ規則の消費ペースが出せる() {
        let item = codexWindow(2, 6 * 86400, minutes: 10080)
        #expect(item.kind == .week)
        let pace = Display.weeklyPace(item.window, now: now)
        #expect(pace?.grade == .good)
        #expect(pace?.text == "1日16%使える")
    }
}

// MARK: 契機

@Suite struct CodexTriggerTests {
    /// 一度取得に成功した後の判定
    private func afterSuccess(now: Double, activity: Double?, started: Double?) -> Bool {
        Codex.shouldFetch(now: now, latestSessionActivity: activity, lastStartedAt: started, hasSucceeded: true)
    }

    /// 一度も取得に成功していない間の判定
    private func beforeSuccess(now: Double, activity: Double?, started: Double?) -> Bool {
        Codex.shouldFetch(now: now, latestSessionActivity: activity, lastStartedAt: started, hasSucceeded: false)
    }

    @Test func 起動直後はセッション記録に関係なく取得する() {
        #expect(Codex.isDue(now: now, lastStartedAt: nil))
        #expect(beforeSuccess(now: now, activity: nil, started: nil))
        #expect(beforeSuccess(now: now, activity: now - 99999, started: nil))
    }

    @Test func 前回の取得の開始から5分たつまでは取得しない() {
        let started = now - 299
        #expect(!Codex.isDue(now: now, lastStartedAt: started))
        #expect(!afterSuccess(now: now, activity: now - 1, started: started))
        #expect(Codex.isDue(now: now, lastStartedAt: now - 300))
        #expect(afterSuccess(now: now, activity: now - 1, started: now - 300))
    }

    @Test func 成功した後はセッション記録が前回の取得の開始より後のときだけ取得する() {
        let started = now - 600
        #expect(afterSuccess(now: now, activity: started + 1, started: started))
        #expect(!afterSuccess(now: now, activity: started, started: started))
        #expect(!afterSuccess(now: now, activity: started - 1, started: started))
        #expect(!afterSuccess(now: now, activity: nil, started: started))
    }

    @Test func 成功した後に使っていない間は取得が続かない() {
        // 取得した後に利用が無ければ，何分たっても取得しない
        let started = now
        for minutes in stride(from: 1.0, through: 120, by: 1) {
            #expect(!afterSuccess(now: now + minutes * 60, activity: now - 10, started: started))
        }
    }

    @Test func 一度も成功していない間も5分たつまでは取り直さない() {
        let started = now - 299
        #expect(!beforeSuccess(now: now, activity: nil, started: started))
        #expect(!beforeSuccess(now: now, activity: started - 1, started: started))
        #expect(!beforeSuccess(now: now, activity: now - 1, started: started))
    }

    @Test func 一度も成功していない間は5分たてばセッション記録に関係なく取り直す() {
        let started = now - 300
        #expect(beforeSuccess(now: now, activity: nil, started: started))
        #expect(beforeSuccess(now: now, activity: started - 1, started: started))
        #expect(beforeSuccess(now: now, activity: started + 1, started: started))
    }
}

// MARK: コマンドの場所とセッション記録の置き場所

@Suite struct CodexLocationTests {
    private let home = "/Users/someone"

    @Test func 探索順は環境変数Homebrewusrlocalホーム以下() {
        #expect(Codex.candidatePaths(environment: ["ZANRYO_CODEX_PATH": "/custom/codex"], home: home) == [
            "/custom/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/Users/someone/.local/bin/codex", "/Users/someone/.homebrew/bin/codex",
        ])
        #expect(Codex.candidatePaths(environment: [:], home: home) == [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/Users/someone/.local/bin/codex", "/Users/someone/.homebrew/bin/codex",
        ])
        // 空の値は未指定として扱う
        #expect(Codex.candidatePaths(environment: ["ZANRYO_CODEX_PATH": ""], home: home).count == 4)
    }

    @Test func 最初に実行できるものを使い無ければ取得しない() {
        let environment = ["ZANRYO_CODEX_PATH": "/custom/codex"]
        #expect(Codex.codexPath(environment: environment, home: home, isExecutable: { _ in true }) == "/custom/codex")
        #expect(Codex.codexPath(
            environment: environment, home: home,
            isExecutable: { $0 == "/usr/local/bin/codex" || $0 == "/Users/someone/.local/bin/codex" })
            == "/usr/local/bin/codex")
        #expect(Codex.codexPath(environment: environment, home: home, isExecutable: { _ in false }) == nil)
    }

    @Test func セッション記録の置き場所は環境変数で差し替えられる() {
        #expect(Codex.sessionsDirectory(environment: [:], home: home) == "/Users/someone/.codex/sessions")
        #expect(Codex.sessionsDirectory(environment: ["ZANRYO_CODEX_SESSIONS_DIR": ""], home: home)
            == "/Users/someone/.codex/sessions")
        #expect(Codex.sessionsDirectory(environment: ["ZANRYO_CODEX_SESSIONS_DIR": "/tmp/s"], home: home) == "/tmp/s")
    }

    @Test func 止める環境変数は1のときだけ働く() {
        #expect(Codex.isDisabled(environment: ["ZANRYO_DISABLE_CODEX": "1"]))
        #expect(!Codex.isDisabled(environment: ["ZANRYO_DISABLE_CODEX": "0"]))
        #expect(!Codex.isDisabled(environment: ["ZANRYO_DISABLE_CODEX": ""]))
        #expect(!Codex.isDisabled(environment: [:]))
    }

    @Test func 子プロセスのPATHにcodexのあるディレクトリとよくある場所を入れる() {
        #expect(Codex.childPath(executable: "/custom/dir/codex", existing: nil)
            == "/custom/dir:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
        // 既にある項目は重ねず，元の PATH は後ろに残す
        #expect(Codex.childPath(executable: "/opt/homebrew/bin/codex", existing: "/usr/bin:/bin:/usr/sbin:/sbin")
            .hasSuffix("/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"))
    }
}

// MARK: 通知

@Suite struct CodexNoticeTests {
    private func pending(
        _ windows: [CodexWindow], enabled: Bool = true, notified: [CodexWindowKind: Double] = [:]
    ) -> [CodexNotice] {
        Codex.pendingNotices(
            state: CodexState(windows: windows, fetchedAt: now), now: now, enabled: enabled, notified: notified)
    }

    @Test func 使用率80パーセントで通知し79パーセントでは通知しない() {
        #expect(pending([codexWindow(80, 6000, minutes: 10080)]).count == 1)
        #expect(pending([codexWindow(79.4, 6000, minutes: 10080)]).isEmpty)
    }

    @Test func 題名と本文() {
        let notices = pending([codexWindow(82, 6120, minutes: 300), codexWindow(91, 3 * 86400 + 5 * 3600, minutes: 10080)])
        #expect(notices.map(\.title) == [
            "Codexの5時間枠の使用率が80%を超えました", "Codexの週枠の使用率が80%を超えました",
        ])
        #expect(notices.map(\.body) == ["使用率 82%．リセットまで 1h42m", "使用率 91%．リセットまで 3d05h"])
        #expect(notices.map(\.kind) == [.fiveHour, .week])
        #expect(notices.map(\.resetsAt) == [now + 6120, now + 3 * 86400 + 5 * 3600])
    }

    @Test func 同じ枠では1回だけで枠が変わったら再度通知する() {
        let item = codexWindow(85, 6000, minutes: 10080)
        #expect(pending([item], notified: [.week: now + 6000]).isEmpty)
        #expect(pending([item], notified: [.week: now + 6000 - 60]).isEmpty)
        #expect(pending([item], notified: [.week: now + 6000 - 61]).count == 1)
        // 通知済みかどうかは枠の種類ごとに独立している
        #expect(pending([item], notified: [.fiveHour: now + 6000]).count == 1)
    }

    @Test func リセット済みの枠と未取得と切り替えオフでは通知しない() {
        #expect(pending([codexWindow(95, -1, minutes: 10080)]).isEmpty)
        #expect(Codex.pendingNotices(state: nil, now: now, enabled: true, notified: [:]).isEmpty)
        #expect(pending([codexWindow(95, 6000, minutes: 10080)], enabled: false).isEmpty)
    }
}

// MARK: 実行（偽のコマンド）

@Suite struct CodexRunTests {
    /// 決まった動作をする偽のコマンドを一時ディレクトリに作り，body に渡す．本物の codex は実行しない．
    private func withFake(_ script: String, shebang: String = "#!/bin/sh", _ body: (String) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("fake-codex").path
        try Data("\(shebang)\n\(script)\n".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        try body(path)
    }

    /// 標準入力を1行ずつ読み，id 2 の要求が来たら通知の行と応答を返して，標準入力が閉じるまで待つ．
    private func responder(_ response: String) -> String {
        """
        while IFS= read -r line; do
          case "$line" in
            *'"id":1'*) echo '\(initializeResponse)' ;;
            *'"id":2'*) echo '\(notificationLine)'; echo '\(response)'; echo '\(notificationLine)' ;;
          esac
        done
        """
    }

    @Test func 応答があれば読み取れ終了を待たずに戻る() throws {
        try withFake(responder(measuredResponse)) { path in
            let start = Date()
            let windows = Codex.run(executable: path).flatMap(Codex.parse)
            #expect(windows == [CodexWindow(usedPercentage: 2, resetsAt: 1_797_693_171, durationMinutes: 10080)])
            #expect(Date().timeIntervalSince(start) < 5)
        }
        try withFake(responder(twoWindowResponse)) { path in
            #expect(Codex.run(executable: path).flatMap(Codex.parse)?.map(\.kind) == [.fiveHour, .week])
        }
    }

    @Test func 応答の後も終了しないコマンドは終了させる() throws {
        // 標準入力が閉じても終わらない
        try withFake("echo '\(measuredResponse)'\nexec sleep 60") { path in
            let start = Date()
            #expect(Codex.run(executable: path).flatMap(Codex.parse)?.count == 1)
            #expect(Date().timeIntervalSince(start) < 10)
        }
    }

    @Test func 応答なしなら時間切れで読めない() throws {
        try withFake("echo '\(notificationLine)'\nexec sleep 60") { path in
            let start = Date()
            #expect(Codex.run(executable: path, timeout: 1) == nil)
            #expect(Date().timeIntervalSince(start) < 10)
        }
    }

    @Test func ゼロ以外で終了したら時間切れを待たずに読めないと分かる() throws {
        try withFake("echo 'error: not logged in' >&2\nexit 3") { path in
            let start = Date()
            #expect(Codex.run(executable: path).flatMap(Codex.parse) == nil)
            #expect(Date().timeIntervalSince(start) < 5)
        }
        // error の応答を返して0以外で終了
        try withFake(#"echo '{"id":2,"error":{"code":-32600,"message":"no"}}'"# + "\nexit 1") { path in
            #expect(Codex.run(executable: path).flatMap(Codex.parse) == nil)
        }
    }

    @Test func 標準入力を読まずに終了するコマンドに書いても落ちない() throws {
        // パイプの容量を超える入力を書く（相手が終了しているので書き込みは失敗するが，SIGPIPE で落ちない）
        try withFake("exit 0") { path in
            let big = String(repeating: "x", count: 1_000_000) + "\n"
            #expect(Codex.run(executable: path, input: big).flatMap(Codex.parse) == nil)
        }
    }

    @Test func 起動できなければnil() {
        #expect(Codex.run(executable: "/nonexistent/zanryo/codex") == nil)
    }

    @Test func 引数と要求の3行がそのまま渡る() throws {
        let script = """
            echo "arg[$*]"
            while IFS= read -r line; do echo "in[$line]"; case "$line" in *'"id":2'*) echo '\(measuredResponse)' ;; esac; done
            """
        try withFake(script) { path in
            let output = Codex.run(executable: path).map { String(decoding: $0, as: UTF8.self) }
            #expect(output?.hasPrefix("arg[app-server]\n") == true)
            #expect(output?.contains(#"in[{"method":"initialized"}]"#) == true)
            #expect(output?.contains(#"in[{"id":2,"method":"account/rateLimits/read"}]"#) == true)
        }
    }

    @Test func PATHに無いインタプリタに依存するスクリプトでも動く() throws {
        // `#!/usr/bin/env node` の codex と同じ形．インタプリタは codex と同じディレクトリにだけある
        try withFake(responder(measuredResponse), shebang: "#!/usr/bin/env zanryo-fake-interpreter") { path in
            let interpreter = (path as NSString).deletingLastPathComponent + "/zanryo-fake-interpreter"
            try Data("#!/bin/sh\nexec /bin/sh \"$@\"\n".utf8).write(to: URL(fileURLWithPath: interpreter))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: interpreter)
            // GUI アプリと同じく，シェルの PATH が無い状態で起動する
            let windows = Codex.run(executable: path, environment: ["PATH": "/usr/bin:/bin"]).flatMap(Codex.parse)
            #expect(windows?.count == 1)
        }
    }
}
