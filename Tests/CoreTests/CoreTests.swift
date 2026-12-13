import Foundation
import Testing
@testable import ZanryoCore

private let now: Double = 1_797_150_000

private func window(_ used: Double, _ resetsIn: Double) -> RateWindow {
    RateWindow(usedPercentage: used, resetsAt: now + resetsIn)
}

// MARK: 採用規則（仕様書 6.1）

@Suite struct AdoptionTests {
    @Test func 保持値が無ければ採用する() {
        let new = window(10, 3600)
        #expect(UsageState.adopt(held: nil, new: new) == new)
    }

    @Test func resetsAtが60秒を超えて後なら新しい枠として採用する() {
        let held = window(90, 3600)
        let new = window(5, 3600 + 61)
        #expect(UsageState.adopt(held: held, new: new) == new)
    }

    @Test func resetsAtが同じなら使用率の大きい方を採用する() {
        let held = window(40, 3600)
        #expect(UsageState.adopt(held: held, new: window(45, 3600)) == window(45, 3600))
        #expect(UsageState.adopt(held: held, new: window(30, 3600)) == held)
        // 差がちょうど60秒までは同じ枠とみなす
        #expect(UsageState.adopt(held: held, new: window(45, 3660)) == window(45, 3660))
        #expect(UsageState.adopt(held: held, new: window(30, 3660)) == held)
        #expect(UsageState.adopt(held: held, new: window(45, 3540)) == window(45, 3540))
    }

    @Test func resetsAtが前なら無視する() {
        let held = window(10, 3600)
        #expect(UsageState.adopt(held: held, new: window(99, 3600 - 61)) == held)
    }

    @Test func 新しい値に枠が無ければ保持値を維持する() {
        let held = window(10, 3600)
        #expect(UsageState.adopt(held: held, new: nil) == held)
        #expect(UsageState.adopt(held: nil, new: nil) == nil)
    }

    @Test func 枠ごとに独立して適用しupdatedAtは新しい方を残す() {
        var state = UsageState()
        state.apply(Snapshot(updatedAt: 200, fiveHour: window(20, 3600), sevenDay: window(40, 86400)))
        state.apply(Snapshot(updatedAt: 100, fiveHour: window(10, 3600), sevenDay: nil))
        #expect(state.fiveHour == window(20, 3600))
        #expect(state.sevenDay == window(40, 86400))
        #expect(state.updatedAt == 200)
        state.apply(Snapshot(updatedAt: 300, fiveHour: window(1, 5 * 3600), sevenDay: window(41, 86400)))
        #expect(state.fiveHour == window(1, 5 * 3600))
        #expect(state.sevenDay == window(41, 86400))
        #expect(state.updatedAt == 300)
    }
}

// MARK: 使用率，リセット済み，値が無い枠

@Suite struct UsedPercentTests {
    @Test func 使用率は四捨五入した整数() {
        #expect(Display.usedPercent(window(23.5, 3600), now: now) == 24)
        #expect(Display.usedPercent(window(41.2, 3600), now: now) == 41)
        #expect(Display.usedPercent(window(0, 3600), now: now) == 0)
        #expect(Display.usedPercent(window(100, 3600), now: now) == 100)
    }

    @Test func 範囲外の使用率は0から100に丸める() {
        #expect(Display.usedPercent(window(130, 3600), now: now) == 100)
        #expect(Display.usedPercent(window(-5, 3600), now: now) == 0)
    }

    @Test func リセット時刻を過ぎた枠は使用率0() {
        #expect(Display.usedPercent(window(95, -1), now: now) == 0)
        #expect(Display.usedPercent(window(95, 0), now: now) == 0)
        #expect(Display.usedPercent(window(95, 1), now: now) == 95)
    }

    @Test func 値が無い枠は横線2本で表示する() {
        #expect(Display.usedPercent(nil, now: now) == nil)
        #expect(Display.percentText(nil) == "--")
        #expect(Display.percentText(76) == "76%")
    }

    @Test func メニューバーの文字列() {
        // 残量 63% / 34% は，使用率 37% / 66% と表示する
        let state = UsageState(fiveHour: window(37, 3600), sevenDay: window(66, 3 * 86400))
        #expect(Display.menuBarSegments(state, now: now).map(\.text).joined(separator: " ") == "5h 37% 週 66%")
        #expect(Display.menuBarSegments(UsageState(), now: now).map(\.text) == ["5h --", "週 --"])
        #expect(Display.menuBarSegments(state, now: now).map(\.label) == ["5h", "週"])
        #expect(Display.menuBarSegments(state, now: now).map(\.value) == ["37%", "66%"])
        #expect(Display.menuBarSegments(state, now: now).map(\.used) == [37, 66])
        // 色と塗る割合は枠ごとに決まる
        #expect(Display.menuBarSegments(state, now: now).map(\.color) == [.green, .yellow])
        #expect(Display.menuBarSegments(state, now: now).map(\.fillFraction) == [0.37, 0.66])
        let mixed = UsageState(fiveHour: window(90, 3600), sevenDay: window(60, 3 * 86400))
        #expect(Display.menuBarSegments(mixed, now: now).map(\.color) == [.red, .yellow])
        #expect(Display.menuBarSegments(mixed, now: now).map(\.fillFraction) == [0.9, 0.6])
    }

    @Test func メニューバーの値なしとリセット済み() {
        // 値が無い枠はバーなし
        let empty = Display.menuBarSegments(UsageState(), now: now)
        #expect(empty.map(\.color) == [nil, nil])
        #expect(empty.map(\.fillFraction) == [0, 0])
        // リセット済みの枠は使用率0%（塗りなし，文字は 0%）
        let reset = Display.menuBarSegments(
            UsageState(fiveHour: window(90, -1), sevenDay: window(100, 0)), now: now)
        #expect(reset.map(\.value) == ["0%", "0%"])
        #expect(reset.map(\.color) == [.green, .green])
        #expect(reset.map(\.fillFraction) == [0, 0])
    }
}

// MARK: 使用率バー（仕様書 7.1）

@Suite struct GaugeTests {
    @Test func 使用率50以下は緑_75以下は黄_それを超えると赤() {
        #expect(Display.gaugeColor(used: 0) == .green)
        #expect(Display.gaugeColor(used: 49) == .green)
        #expect(Display.gaugeColor(used: 50) == .green)
        #expect(Display.gaugeColor(used: 51) == .yellow)
        #expect(Display.gaugeColor(used: 74) == .yellow)
        #expect(Display.gaugeColor(used: 75) == .yellow)
        #expect(Display.gaugeColor(used: 76) == .red)
        #expect(Display.gaugeColor(used: 99) == .red)
        #expect(Display.gaugeColor(used: 100) == .red)
    }

    @Test func 値が無い枠は色なし() {
        #expect(Display.gaugeColor(used: nil) == nil)
    }

    @Test func 塗る割合は使用率の割合() {
        #expect(Display.gaugeFraction(used: 100) == 1)
        #expect(Display.gaugeFraction(used: 51) == 0.51)
        #expect(Display.gaugeFraction(used: 25) == 0.25)
        #expect(Display.gaugeFraction(used: 0) == 0)
        #expect(Display.gaugeFraction(used: nil) == 0)
        // 範囲外は 0〜1 に収める
        #expect(Display.gaugeFraction(used: 120) == 1)
        #expect(Display.gaugeFraction(used: -5) == 0)
    }

    @Test func 塗る幅は区画の幅に割合を掛けた値() {
        #expect(Display.gaugeFillWidth(used: 100, width: 40) == 40)
        #expect(Display.gaugeFillWidth(used: 50, width: 40) == 20)
        #expect(Display.gaugeFillWidth(used: 25, width: 40) == 10)
        #expect(abs(Display.gaugeFillWidth(used: 51, width: 40) - 20.4) < 1e-9)
        #expect(Display.gaugeFillWidth(used: 0, width: 40) == 0)
        #expect(Display.gaugeFillWidth(used: nil, width: 40) == 0)
        #expect(Display.gaugeFillWidth(used: 50, width: 0) == 0)
        #expect(Display.gaugeFillWidth(used: 50, width: -3) == 0)
    }

    @Test func リセット済みの枠は使用率0で塗りなし() {
        let used = Display.usedPercent(window(90, -1), now: now)
        #expect(used == 0)
        #expect(Display.gaugeColor(used: used) == .green)
        #expect(Display.gaugeFillWidth(used: used, width: 40) == 0)
    }
}

// MARK: 残り時間の整形

@Suite struct TimeTextTests {
    @Test func 一日未満は時間と分() {
        #expect(Display.remainingTimeText(resetsAt: now + 1 * 3600 + 42 * 60, now: now) == "1h42m")
        #expect(Display.remainingTimeText(resetsAt: now + 59, now: now) == "0h00m")
        #expect(Display.remainingTimeText(resetsAt: now + 86399, now: now) == "23h59m")
    }

    @Test func 一日以上は日と時間() {
        #expect(Display.remainingTimeText(resetsAt: now + 3 * 86400 + 5 * 3600, now: now) == "3d05h")
        #expect(Display.remainingTimeText(resetsAt: now + 86400, now: now) == "1d00h")
    }

    @Test func リセット済み() {
        #expect(Display.remainingTimeText(resetsAt: now, now: now) == "リセット済み")
        #expect(Display.remainingTimeText(resetsAt: now - 100, now: now) == "リセット済み")
    }

    @Test func 経過時間() {
        #expect(Display.elapsedText(since: now - 30, now: now) == "1分未満")
        #expect(Display.elapsedText(since: now - 180, now: now) == "3分前")
        #expect(Display.elapsedText(since: now - 2 * 3600, now: now) == "2時間前")
        #expect(Display.elapsedText(since: now - 3 * 86400, now: now) == "3日前")
        #expect(Display.elapsedText(since: now + 30, now: now) == "1分未満")
    }

    @Test func 時刻と日時() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 1797150000 = 2026-12-13 17:20:00 JST（日曜）
        #expect(Display.timeText(now, timeZone: tokyo) == "17:20")
        #expect(Display.dateTimeText(now, timeZone: tokyo) == "12/13(日) 17:20")
    }
}

// MARK: 週の消費ペース

@Suite struct PaceTests {
    @Test func 一日12以上は丸() {
        // 残量48%，残り4日 → 1日12%
        let pace = Display.weeklyPace(window(52, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .good, text: "1日12%使える"))
        #expect(pace?.grade.mark == "○")
    }

    @Test func 一日6以上12未満は三角() {
        // 残量47%，残り4日 → 1日11.75%
        #expect(Display.weeklyPace(window(53, 4 * 86400), now: now)?.grade == .tight)
        // 残量24%，残り4日 → 1日6%
        let pace = Display.weeklyPace(window(76, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .tight, text: "1日6%使える"))
        #expect(pace?.grade.mark == "△")
    }

    @Test func 一日6未満はばつ() {
        // 残量23%，残り4日 → 1日5.75%
        let pace = Display.weeklyPace(window(77, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .bad, text: "1日6%使える"))
        #expect(pace?.grade.mark == "×")
    }

    @Test func 残り一日未満は残量だけを示す() {
        // 残量8%，残り12時間 → 1日あたり16%相当なので○，文は残量
        #expect(Display.weeklyPace(window(92, 12 * 3600), now: now) == Pace(grade: .good, text: "残り8%"))
        #expect(Display.weeklyPace(window(99, 12 * 3600), now: now) == Pace(grade: .bad, text: "残り1%"))
        // ちょうど1日は1日あたりの量を示す
        #expect(Display.weeklyPace(window(92, 86400), now: now) == Pace(grade: .tight, text: "1日8%使える"))
    }

    @Test func 値が無いかリセット済みならペースを出さない() {
        #expect(Display.weeklyPace(nil, now: now) == nil)
        #expect(Display.weeklyPace(window(50, -10), now: now) == nil)
    }
}

// MARK: JSONの読み取り

@Suite struct SnapshotTests {
    @Test func 正常なJSONを読む() {
        let json = """
        {"updated_at": 1797150000,
         "rate_limits": {
           "five_hour": {"used_percentage": 23.5, "resets_at": 1797160000},
           "seven_day": {"used_percentage": 41.2, "resets_at": 1797600000}}}
        """
        let snapshot = Snapshot.parse(Data(json.utf8))
        #expect(snapshot == Snapshot(
            updatedAt: 1_797_150_000,
            fiveHour: RateWindow(usedPercentage: 23.5, resetsAt: 1_797_160_000),
            sevenDay: RateWindow(usedPercentage: 41.2, resetsAt: 1_797_600_000)))
    }

    @Test func 欠けた枠や型の合わない枠はnilにする() {
        let json = """
        {"updated_at": "x",
         "rate_limits": {
           "five_hour": {"used_percentage": 23.5},
           "seven_day": {"used_percentage": "41", "resets_at": true},
           "other": 1}}
        """
        #expect(Snapshot.parse(Data(json.utf8)) == Snapshot())
        #expect(Snapshot.parse(Data(#"{"rate_limits": null}"#.utf8)) == Snapshot())
        #expect(Snapshot.parse(Data(#"{"rate_limits": {"seven_day": {"used_percentage": 1, "resets_at": 2}}}"#.utf8))
            == Snapshot(sevenDay: RateWindow(usedPercentage: 1, resetsAt: 2)))
    }

    @Test func 壊れたJSONと空のデータはnilを返す() {
        #expect(Snapshot.parse(Data("{\"updated_at\": 17971".utf8)) == nil)
        #expect(Snapshot.parse(Data()) == nil)
        #expect(Snapshot.parse(Data("[1, 2]".utf8)) == nil)
        #expect(Snapshot.parse(Data("null".utf8)) == nil)
    }

    @Test func ファイル無し_空ファイル_壊れたファイルで落ちない() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("latest.json")

        #expect(Snapshot.load(from: file) == nil)  // ファイル無し
        try Data().write(to: file)
        #expect(Snapshot.load(from: file) == nil)  // 空ファイル
        try Data("{broken".utf8).write(to: file)
        #expect(Snapshot.load(from: file) == nil)  // 壊れたJSON

        // 読めなかったときは保持値がそのまま残る
        var state = UsageState(fiveHour: window(10, 3600))
        if let snapshot = Snapshot.load(from: file) { state.apply(snapshot) }
        #expect(state.fiveHour == window(10, 3600))

        try Data(#"{"updated_at": 5, "rate_limits": {"five_hour": {"used_percentage": 50, "resets_at": 9}}}"#.utf8)
            .write(to: file)
        #expect(Snapshot.load(from: file) == Snapshot(updatedAt: 5, fiveHour: RateWindow(usedPercentage: 50, resetsAt: 9)))
    }
}

// MARK: 使用率が高いときの通知

@Suite struct LowNoticeTests {
    private func pending(
        fiveHour: RateWindow? = nil, sevenDay: RateWindow? = nil,
        enabled: Bool = true, notified: [WindowKind: Double] = [:]
    ) -> [LowNotice] {
        LowNotice.pending(
            state: UsageState(fiveHour: fiveHour, sevenDay: sevenDay),
            now: now, enabled: enabled, notified: notified)
    }

    @Test func しきい値は80でバーの色のしきい値とは独立している() {
        #expect(LowNotice.threshold == 80)
        // 通知のしきい値では，バーはすでに赤（75%超）になっている
        #expect(Display.gaugeColor(used: LowNotice.threshold) == .red)
    }

    @Test func 使用率80パーセントで通知し79パーセントでは通知しない() {
        #expect(pending(fiveHour: window(80, 3600)).map(\.kind) == [.fiveHour])
        #expect(pending(fiveHour: window(79, 3600)).isEmpty)
        #expect(pending(sevenDay: window(80, 86400)).map(\.kind) == [.sevenDay])
        #expect(pending(sevenDay: window(79, 86400)).isEmpty)
    }

    @Test func 題名と本文() {
        let notices = pending(fiveHour: window(82, 6120), sevenDay: window(95, 3 * 86400 + 5 * 3600))
        #expect(notices == [
            LowNotice(kind: .fiveHour, resetsAt: now + 6120,
                      title: "5時間枠の使用率が80%を超えました", body: "使用率 82%．リセットまで 1h42m"),
            LowNotice(kind: .sevenDay, resetsAt: now + 3 * 86400 + 5 * 3600,
                      title: "週枠の使用率が80%を超えました", body: "使用率 95%．リセットまで 3d05h"),
        ])
    }

    @Test func 同じ枠では1回だけ通知する() {
        let notified: [WindowKind: Double] = [.fiveHour: now + 3600]
        #expect(pending(fiveHour: window(85, 3600), notified: notified).isEmpty)
        #expect(pending(fiveHour: window(99, 3600), notified: notified).isEmpty)
        // 差がちょうど60秒までは同じ枠とみなす
        #expect(pending(fiveHour: window(85, 3660), notified: notified).isEmpty)
        #expect(pending(fiveHour: window(85, 3540), notified: notified).isEmpty)
    }

    @Test func 枠が変わったら再度通知する() {
        let notified: [WindowKind: Double] = [.fiveHour: now + 3600]
        // 新しい枠でも，使用率がしきい値に届かない間は通知しない
        #expect(pending(fiveHour: window(10, 3600 + 5 * 3600), notified: notified).isEmpty)
        #expect(pending(fiveHour: window(85, 3600 + 5 * 3600), notified: notified).map(\.kind) == [.fiveHour])
        #expect(pending(fiveHour: window(85, 3661), notified: notified).map(\.kind) == [.fiveHour])
    }

    @Test func 通知済みかどうかは枠ごとに独立している() {
        let notified: [WindowKind: Double] = [.fiveHour: now + 3600]
        let notices = pending(fiveHour: window(85, 3600), sevenDay: window(85, 86400), notified: notified)
        #expect(notices.map(\.kind) == [.sevenDay])
    }

    @Test func リセット済みの枠と値が無い枠では通知しない() {
        #expect(pending(fiveHour: window(95, 0)).isEmpty)
        #expect(pending(fiveHour: window(95, -10), sevenDay: window(95, -10)).isEmpty)
        #expect(pending().isEmpty)
    }

    @Test func 切り替えがオフなら通知しない() {
        #expect(pending(fiveHour: window(95, 3600), sevenDay: window(95, 86400), enabled: false).isEmpty)
    }

    @Test func 起動時にすでにしきい値以上なら通知し通知済みなら通知しない() {
        // 起動直後: 保持値は latest.json を1回読んだものだけ
        var state = UsageState()
        state.apply(Snapshot(updatedAt: now, fiveHour: window(90, 3600), sevenDay: window(30, 86400)))
        let first = LowNotice.pending(state: state, now: now, enabled: true, notified: [:])
        #expect(first.map(\.kind) == [.fiveHour])
        // 再起動しても，保存してある通知済みの記録があれば同じ枠では通知しない
        let again = LowNotice.pending(
            state: state, now: now, enabled: true, notified: [.fiveHour: first[0].resetsAt])
        #expect(again.isEmpty)
    }
}
