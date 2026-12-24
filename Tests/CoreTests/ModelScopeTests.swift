import Foundation
import Testing
@testable import ZanryoCore

/// Haiku での問い合わせの行（観察した形にならった架空の例）．Fable の枠が others にある
let haikuScopesLine = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.05,"resetsAt":1797450000,"status":"allowed"},"seven_day":{"utilization":0.51,"resetsAt":1797458400,"status":"allowed"}},"usageScopes":{"others":{"abc123def456":{"utilization":1,"resets_at":1797458400,"at_limit":true}}}}}"#

/// Fable での問い合わせの行（観察した形にならった架空の例．上限のため拒否された場合）．Fable の枠が claimed にある
let fableScopesLine = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.05,"resetsAt":1797450000,"status":"allowed"},"seven_day":{"utilization":0.51,"resetsAt":1797458400,"status":"allowed"}},"usageScopes":{"claimed":{"usage_scope":"abc123def456","utilization":1,"resets_at":1797458400,"at_limit":true},"others":{}}}}"#

private func line(scopes: String) -> String {
    #"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":100}},"usageScopes":"# + scopes + "}}"
}

private func parseScopes(_ text: String) -> [ModelScope]? {
    Probe.parse(Data(text.utf8))?.modelScopes
}

private func scope(_ id: String, _ used: Double, _ resetsAt: Double, atLimit: Bool = false) -> ModelScope {
    ModelScope(id: id, usedPercentage: used, resetsAt: resetsAt, atLimit: atLimit)
}

// MARK: 読み取り（仕様書 6.7）

@Suite struct ModelScopeParseTests {
    @Test func Haikuの例ではothersにある枠を読む() {
        let snapshot = Probe.parse(Data(haikuScopesLine.utf8))
        #expect(approx(snapshot?.fiveHour, 5, 1_797_450_000))
        #expect(snapshot?.modelScopes == [scope("abc123def456", 100, 1_797_458_400, atLimit: true)])
    }

    @Test func Fableの例ではclaimedにある枠を読む() {
        #expect(parseScopes(fableScopesLine) == [scope("abc123def456", 100, 1_797_458_400, atLimit: true)])
    }

    @Test func usageScopesが無ければnil() {
        #expect(parseScopes(measuredLine) == nil)
        #expect(parseScopes(line(scopes: "null")) == nil)
        #expect(Probe.parse(Data(measuredLine.utf8)) != nil)
    }

    @Test func claimedもothersも空なら空の配列() {
        #expect(parseScopes(line(scopes: #"{"others":{}}"#)) == [])
        #expect(parseScopes(line(scopes: #"{"claimed":null,"others":{}}"#)) == [])
        #expect(parseScopes(line(scopes: "{}")) == [])
    }

    @Test func 枠が2つなら両方を読む() {
        let scopes = parseScopes(line(scopes: #"{"claimed":{"usage_scope":"bbb","utilization":0.2,"resets_at":300},"others":{"aaa":{"utilization":0.9,"resets_at":200,"at_limit":false},"bbb":{"utilization":0.5,"resets_at":300}}}"#))
        #expect(scopes == [scope("bbb", 20, 300), scope("aaa", 90, 200)])
    }

    @Test func 壊れた値ならnil() {
        let broken = [
            #""x""#,
            "[]",
            #"{"others":[]}"#,
            #"{"others":"x"}"#,
            #"{"claimed":"x","others":{}}"#,
            // claimed に枠のIDが無い
            #"{"claimed":{"utilization":1,"resets_at":100},"others":{}}"#,
            // 項目が欠けている，型が合わない
            #"{"others":{"a":{"utilization":1}}}"#,
            #"{"others":{"a":{"resets_at":100}}}"#,
            #"{"others":{"a":{"utilization":"1","resets_at":100}}}"#,
            #"{"others":{"a":{"utilization":true,"resets_at":100}}}"#,
            #"{"others":{"a":{"utilization":1,"resets_at":100,"at_limit":"yes"}}}"#,
            #"{"others":{"a":{"utilization":1,"resets_at":100,"at_limit":1}}}"#,
            #"{"others":{"a":null}}"#,
            #"{"others":{"":{"utilization":1,"resets_at":100}}}"#,
            // 1つでも壊れていれば，読める枠があっても使わない
            #"{"others":{"a":{"utilization":0.5,"resets_at":100},"b":{"utilization":0.5}}}"#,
        ]
        for value in broken {
            #expect(parseScopes(line(scopes: value)) == nil, "\(value)")
        }
        // 使用率と時刻は読めるので，Claude Code の枠はそのまま読む
        #expect(approx(Probe.parse(Data(line(scopes: "[]").utf8))?.fiveHour, 10, 100))
    }

    @Test func at_limitが無ければfalse() {
        #expect(parseScopes(line(scopes: #"{"others":{"a":{"utilization":0.3,"resets_at":100}}}"#))
            == [scope("a", 30, 100)])
        #expect(parseScopes(line(scopes: #"{"others":{"a":{"utilization":0.3,"resets_at":100,"at_limit":null}}}"#))
            == [scope("a", 30, 100)])
    }

    @Test func 複数の行では読めた後の行を使う() {
        let output = haikuScopesLine + "\n" + line(scopes: #"{"others":{}}"#) + "\n" + line(scopes: "[]")
        #expect(parseScopes(output) == [])
    }

    @Test func unifiedWindowsの無い行のusageScopesは読まない() {
        let text = #"{"type":"rate_limit_event","rate_limit_info":{"usageScopes":{"others":{"a":{"utilization":1,"resets_at":100}}}}}"#
        #expect(Probe.parse(Data(text.utf8)) == nil)
    }
}

// MARK: 採用

@Suite struct ModelScopeAdoptTests {
    @Test func 一度も値が無ければnilのまま() {
        var state = UsageState()
        state.applyProbe(Probe.parse(Data(measuredLine.utf8))!, at: 1)
        #expect(state.modelScopes == nil)
    }

    @Test func 同じ枠は使用率の大きい方で新しい枠は採用し古い枠は無視する() {
        var state = UsageState()
        state.applyProbe(Snapshot(modelScopes: [scope("a", 40, 10_000)]), at: 1)
        #expect(state.modelScopes == [scope("a", 40, 10_000)])
        // 同じ枠で小さい値は採用しない
        state.applyProbe(Snapshot(modelScopes: [scope("a", 30, 10_030)]), at: 2)
        #expect(state.modelScopes == [scope("a", 40, 10_000)])
        // 同じ枠で大きい値は採用する
        state.applyProbe(Snapshot(modelScopes: [scope("a", 60, 10_030, atLimit: false)]), at: 3)
        #expect(state.modelScopes == [scope("a", 60, 10_030)])
        // 同じ枠で同じ使用率なら新しい at_limit を使う
        state.applyProbe(Snapshot(modelScopes: [scope("a", 60, 10_030, atLimit: true)]), at: 4)
        #expect(state.modelScopes == [scope("a", 60, 10_030, atLimit: true)])
        // 古い枠は無視する
        state.applyProbe(Snapshot(modelScopes: [scope("a", 99, 5_000)]), at: 5)
        #expect(state.modelScopes == [scope("a", 60, 10_030, atLimit: true)])
        // 新しい枠は使用率が小さくても採用する
        state.applyProbe(Snapshot(modelScopes: [scope("a", 1, 20_000)]), at: 6)
        #expect(state.modelScopes == [scope("a", 1, 20_000)])
    }

    @Test func usageScopesが無い応答では保ち空の応答では消す() {
        var state = UsageState()
        state.applyProbe(Snapshot(modelScopes: [scope("a", 40, 10_000)]), at: 1)
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: 100)), at: 2)
        #expect(state.modelScopes == [scope("a", 40, 10_000)])
        state.applyProbe(Snapshot(modelScopes: []), at: 3)
        #expect(state.modelScopes == [])
        #expect(Display.menuBarSegments(state, now: 0).map(\.label) == ["5h", "週"])
    }

    @Test func 応答に無い枠は消し新しいIDの枠は採用する() {
        var state = UsageState()
        state.applyProbe(Snapshot(modelScopes: [scope("a", 40, 10_000)]), at: 1)
        state.applyProbe(Snapshot(modelScopes: [scope("b", 10, 10_000)]), at: 2)
        #expect(state.modelScopes == [scope("b", 10, 10_000)])
    }

    @Test func ステータスライン由来の値では変わらない() {
        var state = UsageState()
        state.applyProbe(Snapshot(modelScopes: [scope("a", 40, 10_000)]), at: 1)
        state.apply(Snapshot(updatedAt: 5, fiveHour: RateWindow(usedPercentage: 1, resetsAt: 100)))
        #expect(state.modelScopes == [scope("a", 40, 10_000)])
    }
}

// MARK: 表示と通知

@Suite struct ModelScopeDisplayTests {
    let now: Double = 1_000_000

    private func state(_ scopes: [ModelScope]?) -> UsageState {
        var state = UsageState(
            fiveHour: RateWindow(usedPercentage: 5, resetsAt: now + 3600),
            sevenDay: RateWindow(usedPercentage: 51, resetsAt: now + 86400))
        state.modelScopes = scopes
        return state
    }

    @Test func 並びは5h週Faの順() {
        let segments = Display.menuBarSegments(state([scope("a", 37, now + 3600)]), now: now)
        #expect(segments.map(\.text) == ["5h 5", "週 51", "Fa 37"])
        #expect(segments[2].color == .green)
    }

    @Test func 値が無い枠が無い枠が2つ以上ならFaは出さない() {
        #expect(Display.menuBarSegments(state(nil), now: now).map(\.label) == ["5h", "週"])
        #expect(Display.menuBarSegments(state([]), now: now).map(\.label) == ["5h", "週"])
        let two = [scope("a", 10, now + 3600), scope("b", 20, now + 3600)]
        #expect(Display.menuBarSegments(state(two), now: now).map(\.label) == ["5h", "週"])
        #expect(ModelScope.fable(two) == nil)
    }

    @Test func 色は既存と同じ規則でat_limitなら赤() {
        func color(_ used: Double, atLimit: Bool = false) -> GaugeColor? {
            ModelScope.menuBarSegments([scope("a", used, now + 3600, atLimit: atLimit)], now: now).first?.color
        }
        #expect(color(50) == .green)
        #expect(color(51) == .yellow)
        #expect(color(75) == .yellow)
        #expect(color(76) == .red)
        #expect(color(10, atLimit: true) == .red)
    }

    @Test func 上限は読み上げの文字に出す() {
        let segment = ModelScope.menuBarSegments([scope("a", 100, now + 3600, atLimit: true)], now: now)[0]
        #expect(segment.text == "Fa 100 上限")
        #expect(segment.value == "100")
        #expect(segment.fillFraction == 1)
    }

    @Test func リセット時刻を過ぎたら0で上限も解く() {
        let passed = scope("a", 100, now - 1, atLimit: true)
        #expect(!passed.isAtLimit(now: now))
        let segment = ModelScope.menuBarSegments([passed], now: now)[0]
        #expect(segment.text == "Fa 0")
        #expect(segment.color == .green)
    }

    @Test func 通知は80以上で枠ごとに1回() {
        let s = state([scope("a", 85, now + 7200)])
        let notices = LowNotice.pending(state: s, now: now, enabled: true, notified: [:])
        let fable = notices.first { $0.kind == .fable }
        #expect(fable?.title == "Fableの枠の使用率が80%を超えました")
        #expect(fable?.body == "使用率 85%．リセットまで 2h00m")
        #expect(fable?.resetsAt == now + 7200)
        let again = LowNotice.pending(state: s, now: now, enabled: true, notified: [.fable: now + 7200])
        #expect(!again.contains { $0.kind == .fable })
        // 80未満，枠が2つ以上，値が無いときは通知しない
        for scopes in [[scope("a", 79, now + 7200)], [scope("a", 90, now + 7200), scope("b", 90, now + 7200)], nil] {
            #expect(!LowNotice.pending(state: state(scopes), now: now, enabled: true, notified: [:])
                .contains { $0.kind == .fable })
        }
    }
}
