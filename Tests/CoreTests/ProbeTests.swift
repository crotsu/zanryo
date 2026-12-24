import Foundation
import Testing
@testable import ZanryoCore

/// 非対話モードの出力に含まれる行（実測．uuid などは省略）
let measuredLine = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1797178200,"rateLimitType":"five_hour","overageStatus":"rejected","overageDisabledReason":"org_level_disabled","isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.31,"resetsAt":1797178200,"status":"allowed"},"seven_day":{"utilization":0.3,"resetsAt":1797458400,"status":"allowed"}}}}"#

private func parse(_ text: String) -> Snapshot? {
    Probe.parse(Data(text.utf8))
}

func approx(_ window: RateWindow?, _ used: Double, _ resetsAt: Double) -> Bool {
    guard let window else { return false }
    return abs(window.usedPercentage - used) < 1e-9 && window.resetsAt == resetsAt
}

// MARK: 出力の読み取り（仕様書 6.5）

@Suite struct ProbeParseTests {
    @Test func 実測の行から使用率とリセット時刻を読む() {
        let snapshot = parse(measuredLine)
        #expect(approx(snapshot?.fiveHour, 31, 1_797_178_200))
        #expect(approx(snapshot?.sevenDay, 30, 1_797_458_400))
        #expect(snapshot?.updatedAt == nil)
    }

    @Test func 他の行に混ざっていても読む() {
        let output = """
            {"type":"system","subtype":"init","model":"claude-haiku-5-5"}
            {"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}
            \(measuredLine)
            {"type":"result","subtype":"success","result":"ok"}

            """
        let snapshot = parse(output)
        #expect(approx(snapshot?.fiveHour, 31, 1_797_178_200))
        #expect(approx(snapshot?.sevenDay, 30, 1_797_458_400))
    }

    @Test func 片方の枠が無ければある枠だけを読む() {
        let five = parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.5,"resetsAt":100}}}}"#)
        #expect(approx(five?.fiveHour, 50, 100))
        #expect(five?.sevenDay == nil)
        let seven = parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":1,"resetsAt":200}}}}"#)
        #expect(seven?.fiveHour == nil)
        #expect(approx(seven?.sevenDay, 100, 200))
    }

    @Test func 項目が欠けた枠や型が合わない枠は読まない() {
        let snapshot = parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":"0.5","resetsAt":100},"seven_day":{"utilization":0.2}}}}"#)
        #expect(snapshot == nil)
        let half = parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":true,"resetsAt":100},"seven_day":{"utilization":0.2,"resetsAt":300}}}}"#)
        #expect(half?.fiveHour == nil)
        #expect(approx(half?.sevenDay, 20, 300))
    }

    @Test func 関係ない行だけなら読めない() {
        #expect(parse("") == nil)
        #expect(parse("\n\n") == nil)
        #expect(parse(#"{"type":"result","subtype":"success","result":"ok"}"#) == nil)
        // type が違えば，同じ形の項目があっても読まない
        #expect(parse(#"{"type":"other","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.5,"resetsAt":100}}}}"#) == nil)
    }

    @Test func 壊れた行は無視する() {
        #expect(parse("{") == nil)
        #expect(parse("not json") == nil)
        #expect(parse(String(measuredLine.dropLast(5))) == nil)
        #expect(parse("[1,2,3]\nnull\n\"rate_limit_event\"") == nil)
        #expect(Probe.parse(Data([0xff, 0xfe, 0x0a, 0x00])) == nil)
        // 壊れた行があっても，読める行は読む
        let snapshot = parse("{\"type\":\"rate_limit_event\",\n\(measuredLine)\n}}}")
        #expect(approx(snapshot?.fiveHour, 31, 1_797_178_200))
    }

    @Test func unifiedWindowsが無ければ読めない() {
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1797178200,"rateLimitType":"five_hour"}}"#) == nil)
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":null}}"#) == nil)
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{}}}"#) == nil)
        #expect(parse(#"{"type":"rate_limit_event","rate_limit_info":"x"}"#) == nil)
        #expect(parse(#"{"type":"rate_limit_event"}"#) == nil)
    }

    @Test func 該当する行が複数あれば枠ごとに後の行を使う() {
        let output = """
            {"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":100},"seven_day":{"utilization":0.2,"resetsAt":200}}}}
            {"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.15,"resetsAt":100}}}}
            """
        let snapshot = parse(output)
        #expect(approx(snapshot?.fiveHour, 15, 100))
        #expect(approx(snapshot?.sevenDay, 20, 200))
    }

    @Test func 引数は最小の構成でモデルはhaiku() {
        let arguments = Probe.arguments
        #expect(arguments.starts(with: ["-p", "ok"]))
        #expect(arguments.contains("--no-session-persistence"))
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(arguments.contains("--verbose"))
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        #expect(value(after: "--model") == "haiku")
        #expect(value(after: "--output-format") == "stream-json")
        #expect(value(after: "--setting-sources") == "")
        #expect(value(after: "--tools") == "")
    }
}

// MARK: 取り込み

@Suite struct ProbeApplyTests {
    @Test func ステータスライン由来の値と同じ採用規則で取り込む() {
        var state = UsageState()
        state.apply(Snapshot(
            updatedAt: 1000,
            fiveHour: RateWindow(usedPercentage: 3, resetsAt: 1_797_178_200),
            sevenDay: RateWindow(usedPercentage: 27, resetsAt: 1_797_458_400)))
        state.applyProbe(parse(measuredLine)!, at: 2000)
        // 同じ枠なら使用率の大きい方
        #expect(approx(state.fiveHour, 31, 1_797_178_200))
        #expect(approx(state.sevenDay, 30, 1_797_458_400))
        // 同じ枠で使用率が小さい値は採用しない．無い枠は維持する
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 10, resetsAt: 1_797_178_200)), at: 3000)
        #expect(approx(state.fiveHour, 31, 1_797_178_200))
        #expect(approx(state.sevenDay, 30, 1_797_458_400))
        // 新しい枠は採用する
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: 1_797_196_200)), at: 4000)
        #expect(approx(state.fiveHour, 1, 1_797_196_200))
    }

    @Test func 最終更新はステータスライン由来と問い合わせ由来の新しい方() {
        var state = UsageState()
        #expect(state.lastUpdatedAt == nil)
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: 9000)), at: 2000)
        #expect(state.updatedAt == nil)
        #expect(state.probedAt == 2000)
        #expect(state.lastUpdatedAt == 2000)
        state.apply(Snapshot(updatedAt: 1500))
        #expect(state.updatedAt == 1500)
        #expect(state.lastUpdatedAt == 2000)
        state.apply(Snapshot(updatedAt: 2500))
        #expect(state.probedAt == 2000)
        #expect(state.lastUpdatedAt == 2500)
        // 問い合わせ成功時刻は新しい方を残す
        state.applyProbe(Snapshot(), at: 1000)
        #expect(state.probedAt == 2000)
    }
}

// MARK: 契機

@Suite struct ProbeTriggerTests {
    private let now: Double = 1_797_150_000

    private func should(
        activity: Double?, statusline: Double? = nil, succeeded: Double? = nil, started: Double? = nil,
        resets: Double? = nil
    ) -> Bool {
        Probe.shouldProbe(
            now: now, latestSessionActivity: activity.map { now + $0 },
            statuslineUpdatedAt: statusline.map { now + $0 },
            lastSucceededAt: succeeded.map { now + $0 }, lastStartedAt: started.map { now + $0 },
            fiveHourResetsAt: resets.map { now + $0 })
    }

    @Test func 起動直後は手元の値が無く最近のセッション記録があれば問い合わせる() {
        #expect(should(activity: -10))
        #expect(should(activity: -(5 * 3600 - 1)))
    }

    @Test func 起動直後で手元の値が無く記録が5時間より前なら問い合わせない() {
        #expect(!should(activity: -5 * 3600))
        #expect(!should(activity: -86400))
    }

    @Test func 手元の値が記録より古くても保存した開始が記録より新しければ問い合わせない() {
        // 最後の利用が非対話モードで，latest.json の updated_at が古いまま起動し直した場合
        #expect(!should(activity: -1000, statusline: -7200, started: -900))
        #expect(!should(activity: -1000, statusline: -7200, succeeded: -895, started: -900))
        // 保存した開始より後に新しい利用があれば問い合わせる
        #expect(should(activity: -10, statusline: -7200, succeeded: -895, started: -900))
    }

    @Test func 五時間枠のリセット後で記録がリセット前なら問い合わせない() {
        #expect(!should(activity: -1000, statusline: -7200, resets: -600))
        #expect(!should(activity: -601, resets: -600))
        // リセット時刻ちょうどの利用は，新しい枠を始めた利用とみなす
        #expect(should(activity: -600, resets: -600))
    }

    @Test func 五時間枠のリセット後に新しい利用があれば問い合わせる() {
        #expect(should(activity: -10, statusline: -7200, resets: -600))
        #expect(should(activity: -10, statusline: -7200, started: -3600, resets: -600))
    }

    @Test func いま使っているときはリセット時刻の前でも問い合わせる() {
        #expect(should(activity: -10, statusline: -7200, resets: 3600))
        #expect(should(activity: -10, statusline: -7200, started: -900, resets: 3600))
        // 枠の途中でも，最後の利用が5時間より前なら問い合わせない（時計のずれなどで枠の値が古い場合）
        #expect(!should(activity: -5 * 3600, resets: 3600))
    }

    @Test func セッション記録が無ければ問い合わせない() {
        #expect(!should(activity: nil))
        #expect(!should(activity: nil, statusline: -3600, succeeded: -3600, started: -3600))
    }

    @Test func セッション記録が手元の値より後のときだけ問い合わせる() {
        // ステータスライン由来の updated_at との比較
        #expect(should(activity: -599, statusline: -600))
        #expect(!should(activity: -600, statusline: -600))
        #expect(!should(activity: -601, statusline: -600))
        // 前回の問い合わせ成功時刻との比較
        #expect(should(activity: -599, succeeded: -600, started: -610))
        #expect(!should(activity: -600, succeeded: -600, started: -610))
        #expect(!should(activity: -601, succeeded: -600, started: -610))
    }

    @Test func 手元の値の最終更新は二つのうち新しい方() {
        #expect(!should(activity: -700, statusline: -900, succeeded: -600, started: -610))
        #expect(!should(activity: -700, statusline: -600, succeeded: -900, started: -910))
        #expect(should(activity: -500, statusline: -900, succeeded: -600, started: -610))
        #expect(should(activity: -500, statusline: -600, succeeded: -900, started: -910))
    }

    @Test func 失敗した後は新しい利用があるまで再試行しない() {
        // 前回の開始より後に利用が無ければ，何分たっても問い合わせない（成功時刻は無いまま）
        #expect(!should(activity: -700, started: -600))
        #expect(!should(activity: -600, started: -600))
        #expect(!should(activity: -3000, statusline: -90000, started: -2400))
        // 以前の成功より後の利用でも，その後の失敗した試行より前なら問い合わせない
        #expect(!should(activity: -700, succeeded: -2000, started: -600))
        // 前回の開始より後に利用があれば問い合わせる
        #expect(should(activity: -599, started: -600))
        #expect(should(activity: -10, succeeded: -2000, started: -600))
    }

    @Test func 失敗が続いても利用が止まれば問い合わせも止まる() {
        // 1分ごとの判定をたどる．利用は最初の10分だけ続き，問い合わせはすべて失敗する．
        var started: Double?
        var probes: [Double] = []
        for minute in 0...120 {
            let time = now + Double(minute) * 60
            let activity = now + Double(min(minute, 10)) * 60 - 1
            if Probe.shouldProbe(
                now: time, latestSessionActivity: activity, statuslineUpdatedAt: nil,
                lastSucceededAt: nil, lastStartedAt: started) {
                started = time
                probes.append(Double(minute))
            }
        }
        // 利用中は5分ごと．最後の利用より後に始めた問い合わせ（10分）を最後に止まる
        #expect(probes == [0, 5, 10])
    }

    @Test func 前回の開始から5分たつまでは問い合わせない() {
        #expect(!should(activity: -1, started: -299))
        #expect(should(activity: -1, started: -300))
        #expect(should(activity: -1, started: -301))
        // 成功していなくても（失敗でも）間隔を空ける
        #expect(!should(activity: -1, succeeded: nil, started: -10))
        // 成功していても，その後に利用があり5分たてば問い合わせる
        #expect(should(activity: -1, succeeded: -295, started: -300))
        #expect(!should(activity: -1, succeeded: -294, started: -299))
    }

    @Test func ステータスライン由来の記録が5分以内に更新されていれば問い合わせない() {
        #expect(!should(activity: -1, statusline: -299))
        #expect(!should(activity: -1, statusline: -300))
        #expect(should(activity: -1, statusline: -301))
        // 時計のずれで未来の時刻になっていても問い合わせない
        #expect(!should(activity: 100, statusline: 50))
    }

    @Test func 走査の前に分かる条件だけの判定() {
        #expect(Probe.isDue(now: now, statuslineUpdatedAt: nil, lastStartedAt: nil))
        #expect(Probe.isDue(now: now, statuslineUpdatedAt: now - 301, lastStartedAt: now - 300))
        #expect(!Probe.isDue(now: now, statuslineUpdatedAt: now - 300, lastStartedAt: now - 300))
        #expect(!Probe.isDue(now: now, statuslineUpdatedAt: now - 301, lastStartedAt: now - 299))
    }
}

// MARK: 問い合わせの記録

@Suite struct ProbeRecordTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func 保存して読み戻すと同じ記録になる() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(ProbeRecord.fileName)
        var record = ProbeRecord(startedAt: 1_797_150_000)
        record.applyProbe(
            Snapshot(fiveHour: RateWindow(usedPercentage: 31, resetsAt: 1_797_178_200),
                     sevenDay: RateWindow(usedPercentage: 30.5, resetsAt: 1_797_458_400)),
            at: 1_797_150_005)
        try record.save(to: url)
        #expect(ProbeRecord.load(from: url) == record)
        // 一時ファイルは残らない
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [ProbeRecord.fileName])
        // 上書きできる
        record.startedAt = 1_797_150_400
        try record.save(to: url)
        #expect(ProbeRecord.load(from: url) == record)
    }

    @Test func 開始だけの記録も読み戻せる() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sub/\(ProbeRecord.fileName)")
        let record = ProbeRecord(startedAt: 1_797_150_000)
        try record.save(to: url)
        #expect(ProbeRecord.load(from: url) == record)
        #expect(String(decoding: record.encoded(), as: UTF8.self) == #"{"started_at":1797150000}"#)
    }

    @Test func 形はlatest_jsonと同じで枠を足せる() {
        let data = Data(#"{"started_at":10,"succeeded_at":12,"rate_limits":{"five_hour":{"used_percentage":31,"resets_at":100},"seven_day":{"used_percentage":30,"resets_at":200},"future_window":{"used_percentage":5,"resets_at":300}},"updated_at":99}"#.utf8)
        let record = ProbeRecord.parse(data)
        #expect(record?.startedAt == 10)
        #expect(record?.succeededAt == 12)
        #expect(record?.values.fiveHour == RateWindow(usedPercentage: 31, resetsAt: 100))
        #expect(record?.values.sevenDay == RateWindow(usedPercentage: 30, resetsAt: 200))
        #expect(record?.values.updatedAt == nil)
    }

    @Test func 無い壊れている型が合わない場合は落ちずに無しになる() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(ProbeRecord.fileName)
        #expect(ProbeRecord.load(from: url) == nil)
        try Data().write(to: url)
        #expect(ProbeRecord.load(from: url) == nil)
        try Data("{\"started_at\": 12".utf8).write(to: url)
        #expect(ProbeRecord.load(from: url) == nil)
        try Data("[1,2]".utf8).write(to: url)
        #expect(ProbeRecord.load(from: url) == nil)
        // 型が合わない項目は無しとして扱う
        let record = ProbeRecord.parse(Data(#"{"started_at":"x","succeeded_at":true,"rate_limits":{"five_hour":{"used_percentage":"a","resets_at":1}}}"#.utf8))
        #expect(record == ProbeRecord())
    }

    @Test func 記録が無いときは前回の問い合わせが無いものとして判定する() {
        // 保存ファイルが無い・壊れている場合は ProbeRecord() から始まる．最近の利用があれば問い合わせ，
        // 古い利用だけなら問い合わせない
        let now: Double = 1_797_150_000
        let empty = ProbeRecord()
        #expect(Probe.shouldProbe(
            now: now, latestSessionActivity: now - 10, statuslineUpdatedAt: nil,
            lastSucceededAt: empty.succeededAt, lastStartedAt: empty.startedAt,
            fiveHourResetsAt: empty.values.fiveHour?.resetsAt))
        #expect(!Probe.shouldProbe(
            now: now, latestSessionActivity: now - 86400, statuslineUpdatedAt: nil,
            lastSucceededAt: empty.succeededAt, lastStartedAt: empty.startedAt,
            fiveHourResetsAt: empty.values.fiveHour?.resetsAt))
    }

    @Test func 得た枠はその問い合わせの値で置き換え得なかった枠は維持する() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 40, resetsAt: 1000),
                                   sevenDay: RateWindow(usedPercentage: 10, resetsAt: 9000)), at: 40)
        // リセット時刻が前になった値（アカウントの切り替えなど）でも置き換える
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 5, resetsAt: 500)), at: 50)
        #expect(record.values.fiveHour == RateWindow(usedPercentage: 5, resetsAt: 500))
        #expect(record.values.sevenDay == RateWindow(usedPercentage: 10, resetsAt: 9000))
        #expect(record.succeededAt == 50)
    }

    @Test func 未来の開始時刻はいまに縮める() {
        let now: Double = 1_797_150_000
        #expect(ProbeRecord(startedAt: now + 86400).restored(now: now).startedAt == now)
        // 小さなずれ（許容の内）はそのまま
        #expect(ProbeRecord(startedAt: now + 30).restored(now: now).startedAt == now + 30)
        #expect(ProbeRecord(startedAt: now - 600).restored(now: now).startedAt == now - 600)
    }

    @Test func 未来の成功時刻の記録は成功時刻も値も使わない() {
        let now: Double = 1_797_150_000
        let future = ProbeRecord(
            startedAt: now + 86400 - 5, succeededAt: now + 86400,
            values: Snapshot(fiveHour: RateWindow(usedPercentage: 50, resetsAt: now + 86400 + 3600)))
        let restored = future.restored(now: now)
        #expect(restored.succeededAt == nil)
        #expect(restored.values == Snapshot())
        #expect(restored.startedAt == now)
        // 起動時の値にも入らず，問い合わせも止まらない（新しい利用があれば5分後に問い合わせる）
        let state = UsageState.startup(latest: nil, probe: restored)
        #expect(state.fiveHour == nil && state.probedAt == nil)
        #expect(!Probe.shouldProbe(
            now: now, latestSessionActivity: now - 10, statuslineUpdatedAt: nil,
            lastSucceededAt: state.probedAt, lastStartedAt: restored.startedAt))
        #expect(Probe.shouldProbe(
            now: now + 300, latestSessionActivity: now + 290, statuslineUpdatedAt: nil,
            lastSucceededAt: state.probedAt, lastStartedAt: restored.startedAt))
        // 直さなければ，時計が追いつくまで止まる
        #expect(!Probe.shouldProbe(
            now: now + 300, latestSessionActivity: now + 290, statuslineUpdatedAt: nil,
            lastSucceededAt: future.succeededAt, lastStartedAt: now))
        // 許容の内なら使う
        let near = ProbeRecord(succeededAt: now + 30, values: Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: now + 100)))
        #expect(near.restored(now: now) == near)
    }
}

@Suite struct ProbeRecordObservedTests {
    @Test func 枠ごとの時刻を保存して読み戻す() throws {
        var record = ProbeRecord(startedAt: 990)
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: 5000),
                                   sevenDay: RateWindow(usedPercentage: 2, resetsAt: 9000)), at: 1000)
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 3, resetsAt: 5000)), at: 2000)
        #expect(record.fiveHourObservedAt == 2000)
        #expect(record.sevenDayObservedAt == 1000)
        #expect(record.succeededAt == 2000)
        let read = ProbeRecord.parse(record.encoded())
        #expect(read == record)
        #expect(read?.sevenDayObservedAt == 1000)
    }

    @Test func 枠ごとの時刻の無い前の形式は成功時刻で読む() {
        let data = Data(#"{"started_at":990,"succeeded_at":1000,"rate_limits":{"five_hour":{"used_percentage":31,"resets_at":5000},"seven_day":{"used_percentage":30,"resets_at":9000}}}"#.utf8)
        guard var record = ProbeRecord.parse(data) else { Issue.record("読めない"); return }
        #expect(record.observedAt.isEmpty)
        #expect(record.fiveHourObservedAt == 1000 && record.sevenDayObservedAt == 1000)
        // 起動時の比べ方にも成功時刻を使う
        let latest = Snapshot(updatedAt: 1500, sevenDay: RateWindow(usedPercentage: 5, resetsAt: 7000))
        let state = UsageState.startup(latest: latest, probe: record)
        #expect(state.sevenDay == RateWindow(usedPercentage: 5, resetsAt: 7000))
        #expect(state.fiveHour == RateWindow(usedPercentage: 31, resetsAt: 5000))
        // 片方の枠だけの応答の後も，維持した枠は前の成功時刻のまま
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 32, resetsAt: 5000)), at: 2000)
        #expect(record.fiveHourObservedAt == 2000)
        #expect(record.sevenDayObservedAt == 1000)
        #expect(ProbeRecord.parse(record.encoded())?.sevenDayObservedAt == 1000)
    }

    @Test func 枠ごとの時刻が未来の枠は使わない() {
        let now: Double = 1_797_150_000
        let record = ProbeRecord(
            succeededAt: now - 10,
            values: Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: now + 100),
                             sevenDay: RateWindow(usedPercentage: 2, resetsAt: now + 9000)),
            observedAt: ["five_hour": now - 10, "seven_day": now + 86400])
        let restored = record.restored(now: now)
        #expect(restored.values.fiveHour != nil)
        #expect(restored.values.sevenDay == nil)
        #expect(restored.succeededAt == now - 10)
    }

    @Test func 枠ごとの時刻が未来の5時間枠は使わない() {
        let now: Double = 1_797_150_000
        let record = ProbeRecord(
            succeededAt: now - 10,
            values: Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: now + 100),
                             sevenDay: RateWindow(usedPercentage: 2, resetsAt: now + 9000)),
            observedAt: ["five_hour": now + 86400, "seven_day": now - 10])
        let restored = record.restored(now: now)
        #expect(restored.values.fiveHour == nil)
        #expect(restored.observedAt["five_hour"] == nil)
        #expect(restored.values.sevenDay != nil)
    }
}

@Suite struct StartupStateTests {
    private let old = RateWindow(usedPercentage: 60, resetsAt: 10_000)
    private let earlier = RateWindow(usedPercentage: 5, resetsAt: 8_000)

    @Test func 枠ごとに新しい方の記録の値を使う() {
        // latest.json の方が新しい: リセット時刻が前になった値でも latest.json の値を使う
        let latest = Snapshot(updatedAt: 2000, fiveHour: earlier, sevenDay: nil)
        let probe = ProbeRecord(startedAt: 990, succeededAt: 1000,
                                values: Snapshot(fiveHour: old, sevenDay: RateWindow(usedPercentage: 30, resetsAt: 90_000)))
        var state = UsageState.startup(latest: latest, probe: probe)
        #expect(state.fiveHour == earlier)
        // latest.json にその枠が無ければ，問い合わせの値を使う
        #expect(state.sevenDay == RateWindow(usedPercentage: 30, resetsAt: 90_000))
        #expect(state.updatedAt == 2000 && state.probedAt == 1000)
        // その後に同じ latest.json を読み直しても変わらない
        state.apply(latest)
        #expect(state.fiveHour == earlier)
    }

    @Test func 問い合わせの方が新しければ起動直後の取り込みの後も問い合わせの値を使う() {
        // latest.json: 10:00 に 85%・リセット 15:00．アカウントを切り替えて，10:30 の問い合わせで 5%・リセット 13:00
        let latest = Snapshot(updatedAt: 36_000, fiveHour: RateWindow(usedPercentage: 85, resetsAt: 54_000))
        let probed = RateWindow(usedPercentage: 5, resetsAt: 46_800)
        let probe = ProbeRecord(startedAt: 37_790, succeededAt: 37_800, values: Snapshot(fiveHour: probed))
        // アプリの起動直後の流れ: startup の後，refresh() が同じ latest.json を取り込む
        var state = UsageState.startup(latest: latest, probe: probe)
        state.apply(latest)
        #expect(state.fiveHour == probed)
        #expect(state.updatedAt == 36_000 && state.probedAt == 37_800)
        // 起動後の問い合わせの値は，採用規則で取り込まれる（同じ枠で使用率が増えた）
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 7, resetsAt: 46_800)), at: 38_100)
        #expect(state.fiveHour == RateWindow(usedPercentage: 7, resetsAt: 46_800))
        // 起動後に latest.json が新しく書かれたら，採用規則で取り込む
        state.apply(Snapshot(updatedAt: 38_200, fiveHour: RateWindow(usedPercentage: 9, resetsAt: 46_800)))
        #expect(state.fiveHour == RateWindow(usedPercentage: 9, resetsAt: 46_800))
    }

    @Test func 応答に無く維持しただけの枠はより新しいlatest_jsonに負ける() {
        // 09:00 の問い合わせで週枠 90%（旧アカウント）を保存
        var record = ProbeRecord()
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 50, resetsAt: 40_000),
                                   sevenDay: RateWindow(usedPercentage: 90, resetsAt: 300_000)), at: 32_400)
        // 10:00 にアカウントを切り替えて対話的に使った（週枠 5%・リセットは前）
        let latest = Snapshot(updatedAt: 36_000, fiveHour: RateWindow(usedPercentage: 2, resetsAt: 50_000),
                              sevenDay: RateWindow(usedPercentage: 5, resetsAt: 120_000))
        // 11:00 の問い合わせの応答は5時間枠だけ
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 3, resetsAt: 50_000)), at: 39_600)
        #expect(record.succeededAt == 39_600)
        var state = UsageState.startup(latest: latest, probe: record)
        state.apply(latest)
        #expect(state.fiveHour == RateWindow(usedPercentage: 3, resetsAt: 50_000))
        #expect(state.sevenDay == RateWindow(usedPercentage: 5, resetsAt: 120_000))
        #expect(state.probedAt == 39_600)
    }

    @Test func 応答に無く維持しただけの5時間枠はより新しいlatest_jsonに負ける() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 90, resetsAt: 40_000),
                                   sevenDay: RateWindow(usedPercentage: 30, resetsAt: 300_000)), at: 32_400)
        let latest = Snapshot(updatedAt: 36_000, fiveHour: RateWindow(usedPercentage: 2, resetsAt: 38_000))
        // 次の問い合わせの応答は週枠だけ
        record.applyProbe(Snapshot(sevenDay: RateWindow(usedPercentage: 31, resetsAt: 300_000)), at: 39_600)
        var state = UsageState.startup(latest: latest, probe: record)
        state.apply(latest)
        #expect(state.fiveHour == RateWindow(usedPercentage: 2, resetsAt: 38_000))
        #expect(state.sevenDay == RateWindow(usedPercentage: 31, resetsAt: 300_000))
    }

    @Test func 同じ時刻ならlatest_jsonの値を使う() {
        let latest = Snapshot(updatedAt: 2000, fiveHour: old, sevenDay: RateWindow(usedPercentage: 1, resetsAt: 90_000))
        let probe = ProbeRecord(succeededAt: 2000, values: Snapshot(fiveHour: earlier, sevenDay: RateWindow(usedPercentage: 2, resetsAt: 80_000)),
                                observedAt: ["five_hour": 2000, "seven_day": 2000])
        let state = UsageState.startup(latest: latest, probe: probe)
        #expect(state.fiveHour == old)
        #expect(state.sevenDay == RateWindow(usedPercentage: 1, resetsAt: 90_000))
    }

    @Test func 未来のupdated_atで起動した後も新しい記録を取り込む() {
        let now: Double = 1_797_150_000
        let latest = Snapshot(updatedAt: now + 3600, fiveHour: RateWindow(usedPercentage: 10, resetsAt: now + 7200))
        var state = UsageState.startup(latest: latest, probe: nil)
        state.apply(latest)
        #expect(state.fiveHour?.usedPercentage == 10)
        // 時計を直した後に書かれた記録（updated_at は起動時の記録より前）も，採用規則で取り込む
        state.apply(Snapshot(updatedAt: now + 60, fiveHour: RateWindow(usedPercentage: 85, resetsAt: now + 7200)))
        #expect(state.fiveHour?.usedPercentage == 85)
    }

    @Test func 起動時と同じ秒に書かれた別の内容は取り込む() {
        let latest = Snapshot(updatedAt: 2000, fiveHour: RateWindow(usedPercentage: 10, resetsAt: 10_000))
        var state = UsageState.startup(latest: latest, probe: nil)
        state.apply(latest)
        state.apply(Snapshot(updatedAt: 2000, fiveHour: RateWindow(usedPercentage: 12, resetsAt: 10_000)))
        #expect(state.fiveHour?.usedPercentage == 12)
    }

    @Test func updated_atの無い同じ記録は取り込み直さない() {
        let latest = Snapshot(fiveHour: RateWindow(usedPercentage: 85, resetsAt: 54_000))
        let probed = RateWindow(usedPercentage: 5, resetsAt: 46_800)
        let probe = ProbeRecord(succeededAt: 37_800, values: Snapshot(fiveHour: probed))
        var state = UsageState.startup(latest: latest, probe: probe)
        state.apply(latest)
        #expect(state.fiveHour == probed)
        // 内容が変わった記録は採用規則で取り込む
        state.apply(Snapshot(fiveHour: RateWindow(usedPercentage: 9, resetsAt: 46_800)))
        #expect(state.fiveHour == RateWindow(usedPercentage: 9, resetsAt: 46_800))
    }

    // 起動時の例: latest.json は 10:00 に 85%・リセット 54000，問い合わせは 10:30 に 5%・リセット 46800
    private let startupLatest = Snapshot(updatedAt: 36_000, fiveHour: RateWindow(usedPercentage: 85, resetsAt: 54_000))
    private let startupProbe = ProbeRecord(
        startedAt: 37_790, succeededAt: 37_800, values: Snapshot(fiveHour: RateWindow(usedPercentage: 5, resetsAt: 46_800)))

    @Test func 起動時と同じlatest_jsonを何度読み直しても選んだ値が残る() {
        var state = UsageState.startup(latest: startupLatest, probe: startupProbe)
        state.apply(startupLatest)  // 起動直後の refresh
        state.apply(startupLatest)  // 1分後の refresh
        state.apply(startupLatest)
        #expect(state.fiveHour == RateWindow(usedPercentage: 5, resetsAt: 46_800))
        #expect(state.updatedAt == 36_000)
    }

    @Test func 起動後の問い合わせの直後に同じlatest_jsonを読み直しても問い合わせの値が残る() {
        var state = UsageState.startup(latest: startupLatest, probe: startupProbe)
        state.apply(startupLatest)
        // 問い合わせ完了の処理は applyProbe の後に refresh を呼ぶ
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 7, resetsAt: 46_800)), at: 38_100)
        state.apply(startupLatest)
        #expect(state.fiveHour == RateWindow(usedPercentage: 7, resetsAt: 46_800))
        #expect(state.probedAt == 38_100)
    }

    @Test func 違う記録を一度取り込んだら起動時の扱いは終わる() {
        var state = UsageState.startup(latest: startupLatest, probe: startupProbe)
        state.apply(startupLatest)
        let other = Snapshot(updatedAt: 38_000, fiveHour: RateWindow(usedPercentage: 6, resetsAt: 46_800))
        state.apply(other)
        #expect(state.fiveHour == RateWindow(usedPercentage: 6, resetsAt: 46_800))
        // 起動時の記録がまた読まれたら，採用規則で取り込む（リセット時刻が後なので新しい枠として採用）
        state.apply(startupLatest)
        #expect(state.fiveHour == RateWindow(usedPercentage: 85, resetsAt: 54_000))
    }

    @Test func 同じ記録かどうかは週枠とupdated_atも比べる() {
        let five = RateWindow(usedPercentage: 10, resetsAt: 10_000)
        let latest = Snapshot(updatedAt: 2000, fiveHour: five, sevenDay: RateWindow(usedPercentage: 20, resetsAt: 90_000))
        // 週枠だけが違う記録は取り込む
        var state = UsageState.startup(latest: latest, probe: nil)
        state.apply(latest)
        state.apply(Snapshot(updatedAt: 2000, fiveHour: five, sevenDay: RateWindow(usedPercentage: 30, resetsAt: 90_000)))
        #expect(state.sevenDay == RateWindow(usedPercentage: 30, resetsAt: 90_000))
        // 値が同じで updated_at だけ新しい記録は取り込み，最終更新時刻が進む
        var state2 = UsageState.startup(latest: latest, probe: nil)
        state2.apply(latest)
        state2.apply(Snapshot(updatedAt: 2100, fiveHour: five, sevenDay: RateWindow(usedPercentage: 20, resetsAt: 90_000)))
        #expect(state2.updatedAt == 2100)
        #expect(state2.lastUpdatedAt == 2100)
    }

    @Test func 片方だけなら片方の値を使う() {
        #expect(UsageState.startup(latest: nil, probe: nil) == UsageState())
        let latest = Snapshot(updatedAt: 1000, fiveHour: old)
        var onlyLatest = UsageState(fiveHour: old, updatedAt: 1000)
        onlyLatest.startupLatest = latest
        #expect(UsageState.startup(latest: latest, probe: nil) == onlyLatest)
        // 成功していない記録（開始だけ）の値は使わない
        let started = ProbeRecord(startedAt: 3000, values: Snapshot(fiveHour: earlier))
        #expect(UsageState.startup(latest: latest, probe: started) == onlyLatest)
        // updated_at の無い latest.json は，問い合わせより古いものとして扱う
        let noTime = Snapshot(fiveHour: old)
        let probe = ProbeRecord(succeededAt: 2000, values: Snapshot(fiveHour: earlier))
        #expect(UsageState.startup(latest: noTime, probe: probe).fiveHour == earlier)
    }
}

// MARK: コマンドの場所

@Suite struct ProbeLocationTests {
    private let home = "/Users/someone"
    private let standard = ["/Users/someone/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]

    @Test func 探索順は環境変数ホーム以下Homebrewusrlocal() {
        #expect(Probe.candidatePaths(environment: [:], home: home) == standard)
        #expect(Probe.candidatePaths(environment: ["ZANRYO_CLAUDE_PATH": "/x/fake"], home: home) == ["/x/fake"] + standard)
        #expect(Probe.candidatePaths(environment: ["ZANRYO_CLAUDE_PATH": ""], home: home) == standard)
    }

    @Test func 最初に実行できるものを使う() {
        let environment = ["ZANRYO_CLAUDE_PATH": "/x/fake"]
        func find(_ executable: Set<String>) -> String? {
            Probe.claudePath(environment: environment, home: home) { executable.contains($0) }
        }
        #expect(find(Set(["/x/fake"] + standard)) == "/x/fake")
        #expect(find(Set(standard)) == standard[0])
        #expect(find([standard[1], standard[2]]) == standard[1])
        #expect(find([standard[2]]) == standard[2])
        #expect(find(["/somewhere/else/claude"]) == nil)
        #expect(find([]) == nil)
    }
}

// MARK: セッション記録の走査

@Suite struct SessionActivityTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL, modified: Double) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(manager.createFile(atPath: url.path, contents: nil))
        try manager.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
    }

    @Test func 置き場所は環境変数で差し替えられる() {
        #expect(Probe.projectsDirectory(environment: [:], home: "/Users/someone") == "/Users/someone/.claude/projects")
        #expect(Probe.projectsDirectory(environment: ["ZANRYO_PROJECTS_DIR": ""], home: "/Users/someone") == "/Users/someone/.claude/projects")
        #expect(Probe.projectsDirectory(environment: ["ZANRYO_PROJECTS_DIR": "/tmp/p"], home: "/Users/someone") == "/tmp/p")
    }

    @Test func 下の階層も含めてjsonlの最も新しい更新時刻を返す() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("a/one.jsonl"), modified: 1000)
        try touch(root.appendingPathComponent("b/two.jsonl"), modified: 3000)
        try touch(root.appendingPathComponent("b/session/subagents/three.jsonl"), modified: 5000)
        try touch(root.appendingPathComponent("top.jsonl"), modified: 2000)
        // jsonl 以外と，jsonl という名前のディレクトリは見ない
        try touch(root.appendingPathComponent("b/newer.json"), modified: 9000)
        try touch(root.appendingPathComponent("b/notes.txt"), modified: 9000)
        try touch(root.appendingPathComponent("dir.jsonl/inner.txt"), modified: 9000)
        #expect(Probe.latestSessionActivity(in: root) == 5000)
    }

    @Test func 空のディレクトリや存在しないディレクトリでは無しになる() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Probe.latestSessionActivity(in: root) == nil)
        try touch(root.appendingPathComponent("a/notes.txt"), modified: 1000)
        #expect(Probe.latestSessionActivity(in: root) == nil)
        #expect(Probe.latestSessionActivity(in: root.appendingPathComponent("missing")) == nil)
    }
}

// MARK: 実行（偽のコマンド）

@Suite struct ProbeRunTests {
    /// 決まった動作をする偽のコマンドを一時ディレクトリに作り，body に渡す．本物の claude は実行しない．
    private func withFake(_ script: String, _ body: (String) -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("fake-claude").path
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        body(path)
    }

    private let rejectedLine = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","unifiedWindows":{"five_hour":{"utilization":1,"resetsAt":1797178200,"status":"rejected"},"seven_day":{"utilization":0.42,"resetsAt":1797458400,"status":"allowed"}}}}"#

    @Test func ゼロで終了したら出力を読み取れる() throws {
        try withFake("echo '{\"type\":\"system\"}'\necho '\(measuredLine)'\nexit 0") { path in
            let snapshot = Probe.run(executable: path).flatMap(Probe.parse)
            #expect(approx(snapshot?.fiveHour, 31, 1_797_178_200))
            #expect(approx(snapshot?.sevenDay, 30, 1_797_458_400))
        }
    }

    @Test func ゼロ以外で終了してもrate_limit_eventがあれば読み取れる() throws {
        try withFake("echo '\(rejectedLine)'\necho 'error' >&2\nexit 1") { path in
            let snapshot = Probe.run(executable: path).flatMap(Probe.parse)
            #expect(approx(snapshot?.fiveHour, 100, 1_797_178_200))
            #expect(approx(snapshot?.sevenDay, 42, 1_797_458_400))
            // 読み取れたので成功として扱い，表示に反映される
            var state = UsageState(fiveHour: RateWindow(usedPercentage: 60, resetsAt: 1_797_178_200))
            state.applyProbe(snapshot!, at: 1_797_170_000)
            #expect(Display.usedPercent(state.fiveHour, now: 1_797_170_000) == 100)
            #expect(state.probedAt == 1_797_170_000)
        }
    }

    @Test func ゼロ以外で終了しrate_limit_eventが無ければ読み取れない() throws {
        try withFake("echo '{\"type\":\"result\",\"is_error\":true}'\nexit 1") { path in
            #expect(Probe.run(executable: path) != nil)
            #expect(Probe.run(executable: path).flatMap(Probe.parse) == nil)
        }
        try withFake("exit 2") { path in
            #expect(Probe.run(executable: path).flatMap(Probe.parse) == nil)
        }
    }

    @Test func 時間切れなら出力があっても使わず終了させる() throws {
        try withFake("echo '\(measuredLine)'\nexec sleep 60") { path in
            let start = Date()
            #expect(Probe.run(executable: path, timeout: 1) == nil)
            #expect(Date().timeIntervalSince(start) < 10)
        }
    }

    @Test func 起動できなければnil() {
        #expect(Probe.run(executable: "/nonexistent/zanryo/claude") == nil)
    }

    @Test func 標準入力は閉じられ引数はそのまま渡る() throws {
        try withFake("if IFS= read -r line; then echo stdin=data; else echo stdin=eof; fi\nfor a in \"$@\"; do echo \"arg[$a]\"; done") { path in
            let output = Probe.run(executable: path).map { String(decoding: $0, as: UTF8.self) }
            #expect(output?.hasPrefix("stdin=eof\n") == true)
            #expect(output?.contains("arg[--model]\narg[haiku]\n") == true)
            #expect(output?.contains("arg[--setting-sources]\narg[]\n") == true)
        }
    }
}
