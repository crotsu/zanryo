import Foundation
import Testing
@testable import ZanryoCore

// MARK: モデル専用の枠の保存と読み戻し（仕様書 6.5，6.7）

/// 再起動の流れを模す: 記録を JSON に書き出し，読み直して整え，起動時の値を作る．
private func restart(_ record: ProbeRecord, latest: Snapshot? = nil, now: Double) -> UsageState {
    let loaded = ProbeRecord.parse(record.encoded())?.restored(now: now)
    return UsageState.startup(latest: latest, probe: loaded)
}

/// 枠のIDを除いた中身（使用率，リセット時刻，上限）．IDは保存しないため，読み戻した後はこれで比べる．
private func contents(_ scopes: [ModelScope]?) -> [[Double]]? {
    scopes?.map { [$0.window.usedPercentage, $0.window.resetsAt, $0.atLimit ? 1 : 0] }
}

private func scope(_ id: String, _ used: Double, _ resetsAt: Double, atLimit: Bool = false) -> ModelScope {
    ModelScope(id: id, usedPercentage: used, resetsAt: resetsAt, atLimit: atLimit)
}

private func json(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

@Suite struct ModelScopeRecordTests {
    let now: Double = 1_797_400_000

    @Test func 問い合わせで得た枠を保存し起動直後にFaが出る() {
        var record = ProbeRecord(startedAt: now - 10)
        record.applyProbe(Probe.parse(Data(haikuScopesLine.utf8))!, at: now - 5)
        let state = restart(record, now: now)
        #expect(contents(state.modelScopes) == [[100, 1_797_458_400, 1]])
        #expect(Display.menuBarSegments(state, now: now).map(\.text) == ["5h 5", "週 51", "Fa 100 上限"])
        #expect(Display.menuBarSegments(state, now: now).last?.color == .red)
    }

    @Test func 枠のIDは保存しない() {
        var record = ProbeRecord(startedAt: now - 10)
        record.applyProbe(Probe.parse(Data(haikuScopesLine.utf8))!, at: now - 5)
        let text = String(decoding: record.encoded(), as: UTF8.self)
        #expect(!text.contains("abc123def456"))
        #expect(text.contains("model_scopes"))
    }

    @Test func 応答に情報が無ければ前の値と時刻を残す() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 40, now + 3600)]), at: now - 100)
        record.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: now + 100)), at: now - 50)
        let saved = json(record.encoded())["model_scopes"] as? [String: Any]
        #expect(Snapshot.number(saved?["observed_at"]) == now - 100)
        #expect(contents(restart(record, now: now).modelScopes) == [[40, now + 3600, 0]])
    }

    @Test func 空の配列は空として保存し起動後もFaを出さない() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 40, now + 3600)]), at: now - 100)
        record.applyProbe(Snapshot(modelScopes: []), at: now - 50)
        let state = restart(record, now: now)
        #expect(state.modelScopes == [])
        #expect(Display.menuBarSegments(state, now: now).map(\.label) == ["5h", "週"])
    }

    @Test func 枠が2つでも中身を保存しFaは出さない() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 10, now + 3600), scope("b", 20, now + 7200, atLimit: true)]), at: now - 5)
        let state = restart(record, now: now)
        #expect(contents(state.modelScopes) == [[10, now + 3600, 0], [20, now + 7200, 1]])
        // 読み戻した枠のIDは重ならない（パネルで枠ごとに並べるため）
        #expect(Set(state.modelScopes?.map(\.id) ?? []).count == 2)
        #expect(Display.menuBarSegments(state, now: now).map(\.label) == ["5h", "週"])
    }

    @Test func 前の形式の記録も読めてモデル専用の枠は無い扱い() {
        let old = #"{"started_at":1797399000,"succeeded_at":1797399005,"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1797410000}}}"#
        let record = ProbeRecord.parse(Data(old.utf8))
        #expect(record != nil)
        #expect(record?.succeededAt == 1_797_399_005)
        let state = UsageState.startup(latest: nil, probe: record?.restored(now: now))
        #expect(state.modelScopes == nil)
        #expect(approx(state.fiveHour, 23.5, 1_797_410_000))
    }

    @Test func 壊れたmodel_scopesは無しとして読み他の値は読む() {
        let broken = [
            #""x""#,
            #"{"observed_at":1797399005}"#,
            #"{"observed_at":1797399005,"scopes":"x"}"#,
            #"{"observed_at":1797399005,"scopes":[{"used_percentage":10}]}"#,
            #"{"observed_at":1797399005,"scopes":[{"used_percentage":"10","resets_at":1}]}"#,
            #"{"observed_at":1797399005,"scopes":[{"used_percentage":10,"resets_at":1,"at_limit":"yes"}]}"#,
        ]
        for value in broken {
            let text = #"{"succeeded_at":1797399005,"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":1797410000}},"model_scopes":"# + value + "}"
            let record = ProbeRecord.parse(Data(text.utf8))
            #expect(record != nil, "\(value)")
            let state = UsageState.startup(latest: nil, probe: record)
            #expect(state.modelScopes == nil, "\(value)")
            #expect(approx(state.fiveHour, 5, 1_797_410_000), "\(value)")
        }
    }

    @Test func 手で書いた形式を読む() {
        let text = #"{"succeeded_at":1797399005,"model_scopes":{"observed_at":1797399005,"scopes":[{"used_percentage":100,"resets_at":1797458400,"at_limit":true}]}}"#
        let state = UsageState.startup(latest: nil, probe: ProbeRecord.parse(Data(text.utf8))?.restored(now: now))
        #expect(contents(state.modelScopes) == [[100, 1_797_458_400, 1]])
        // at_limit の無い枠は false．observed_at が無ければ成功時刻を使う
        let plain = #"{"succeeded_at":1797399005,"model_scopes":{"scopes":[{"used_percentage":30,"resets_at":1797458400}]}}"#
        let restored = UsageState.startup(latest: nil, probe: ProbeRecord.parse(Data(plain.utf8))?.restored(now: now))
        #expect(contents(restored.modelScopes) == [[30, 1_797_458_400, 0]])
    }

    @Test func 未来の時刻の値は使わない() {
        // 成功時刻が未来: 値をすべて使わない
        var future = ProbeRecord()
        future.applyProbe(Snapshot(modelScopes: [scope("a", 40, now + 3600)]), at: now + 3600)
        #expect(restart(future, now: now).modelScopes == nil)
        // 成功時刻は今でも，モデル専用の枠を得た時刻が未来なら，その枠だけ使わない
        let text = #"{"succeeded_at":1797399005,"rate_limits":{"five_hour":{"used_percentage":5,"resets_at":1797410000}},"model_scopes":{"observed_at":1797500000,"scopes":[{"used_percentage":40,"resets_at":1797458400}]}}"#
        let state = UsageState.startup(latest: nil, probe: ProbeRecord.parse(Data(text.utf8))?.restored(now: now))
        #expect(state.modelScopes == nil)
        #expect(approx(state.fiveHour, 5, 1_797_410_000))
        // 許容（60秒）以内のずれは使う
        var near = ProbeRecord()
        near.applyProbe(Snapshot(modelScopes: [scope("a", 40, now + 3600)]), at: now + 30)
        #expect(contents(restart(near, now: now).modelScopes) == [[40, now + 3600, 0]])
    }

    @Test func 成功していない記録の値は使わない() {
        let text = #"{"started_at":1797399000,"model_scopes":{"observed_at":1797399005,"scopes":[{"used_percentage":40,"resets_at":1797458400}]}}"#
        #expect(UsageState.startup(latest: nil, probe: ProbeRecord.parse(Data(text.utf8))).modelScopes == nil)
    }

    @Test func 読み戻した値はリセット時刻を過ぎれば0で上限も解く() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 100, now + 600, atLimit: true)]), at: now - 5)
        let state = restart(record, now: now)
        #expect(Display.menuBarSegments(state, now: now).last?.text == "Fa 100 上限")
        let later = now + 601
        #expect(Display.menuBarSegments(state, now: later).last?.text == "Fa 0")
        #expect(Display.menuBarSegments(state, now: later).last?.color == .green)
    }

    @Test func 起動後の問い合わせは今の採用規則で取り込む() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 100, now + 3600, atLimit: true)]), at: now - 5)
        var state = restart(record, now: now)
        // 新しい枠は採用する
        state.applyProbe(Snapshot(modelScopes: [scope("a", 2, now + 90000)]), at: now + 10)
        #expect(contents(state.modelScopes) == [[2, now + 90000, 0]])
        // 応答に情報が無ければ保つ．空なら消す
        state.applyProbe(Snapshot(fiveHour: RateWindow(usedPercentage: 1, resetsAt: now + 100)), at: now + 20)
        #expect(contents(state.modelScopes) == [[2, now + 90000, 0]])
        state.applyProbe(Snapshot(modelScopes: []), at: now + 30)
        #expect(state.modelScopes == [])
    }

    @Test func 記録には採用規則を使わず応答の値で置き換える() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 90, now + 3600)]), at: now - 100)
        record.applyProbe(Snapshot(modelScopes: [scope("a", 10, now + 600)]), at: now - 50)
        #expect(contents(restart(record, now: now).modelScopes) == [[10, now + 600, 0]])
    }

    @Test func 読み戻した枠は起動後の最初の応答と比べずに置き換わる() {
        var record = ProbeRecord()
        record.applyProbe(Snapshot(modelScopes: [scope("a", 100, now + 3600, atLimit: true)]), at: now - 5)
        var state = restart(record, now: now)
        #expect(Display.menuBarSegments(state, now: now).last?.text == "Fa 100 上限")
        // 同じリセット時刻で使用率が小さい応答でも，仮のIDの枠とは同じ枠とみなさず，そのまま採用する
        state.applyProbe(Snapshot(modelScopes: [scope("a", 2, now + 3600)]), at: now + 10)
        #expect(contents(state.modelScopes) == [[2, now + 3600, 0]])
        let segment = Display.menuBarSegments(state, now: now + 10).last
        #expect(segment?.text == "Fa 2")
        #expect(segment?.color == .green)
    }

    @Test func 成功時刻が未来ならmodel_scopesも捨てる() {
        let text = #"{"succeeded_at":"# + "\(Int(now + 3600))" + #","model_scopes":{"observed_at":"# + "\(Int(now - 100))"
            + #","scopes":[{"used_percentage":40,"resets_at":1797458400}]}}"#
        let parsed = ProbeRecord.parse(Data(text.utf8))
        #expect(parsed?.modelScopes != nil)
        let restored = parsed?.restored(now: now)
        #expect(restored?.modelScopes == nil)
        #expect(restored?.modelScopesObservedAt == nil)
        #expect(restored?.succeededAt == nil)
    }

    @Test func observed_atが無ければ成功時刻を得た時刻にする() {
        let text = #"{"succeeded_at":1797399005,"model_scopes":{"scopes":[{"used_percentage":30,"resets_at":1797458400}]}}"#
        let record = ProbeRecord.parse(Data(text.utf8))
        #expect(record?.modelScopesObservedAt == 1_797_399_005)
        // 書き直しても同じ時刻が残る
        let rewritten = record.map { json($0.encoded())["model_scopes"] as? [String: Any] }
        #expect(Snapshot.number(rewritten??["observed_at"]) == 1_797_399_005)
        // 成功時刻も無ければ時刻は無い
        let none = ProbeRecord.parse(Data(#"{"model_scopes":{"scopes":[]}}"#.utf8))
        #expect(none?.modelScopes == [])
        #expect(none?.modelScopesObservedAt == nil)
    }

    @Test func 保存したat_limitが数値なら壊れた値として扱う() {
        for value in ["1", "0", "1.0"] {
            let text = #"{"succeeded_at":1797399005,"model_scopes":{"observed_at":1797399005,"scopes":[{"used_percentage":40,"resets_at":1797458400,"at_limit":"#
                + value + "}]}}"
            let record = ProbeRecord.parse(Data(text.utf8))
            #expect(record != nil, "\(value)")
            #expect(record?.modelScopes == nil, "\(value)")
            #expect(record?.modelScopesObservedAt == nil, "\(value)")
        }
    }
}
