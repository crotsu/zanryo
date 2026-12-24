import Foundation
import Testing
@testable import ZanryoCore

/// Codex だけを使う人の表示（Claude Code の値が無く，Codex の区画があるときは 5h と週を出さない）．
@Suite struct CodexOnlyDisplayTests {
    let now: Double = 1_797_150_000

    /// 区画の幅（メニューバーの文字10ptで測った値．アプリの `GaugeImage.segmentWidth` と同じ）
    static let widths: [String: Double] = ["5h": 35, "週": 32, "Fa": 34, "Cx": 35, "C5h": 43, "C週": 40]
    static let gap = 3.0
    static let groupGap = 7.0

    func layout(_ groups: [[MenuBarSegment]]) -> [Display.PlacedSegment] {
        Display.menuBarLayout(groups, gap: Self.gap, groupGap: Self.groupGap) { Self.widths[$0] ?? 0 }
    }

    func width(_ groups: [[MenuBarSegment]]) -> Double { Display.menuBarWidth(layout(groups)) }

    var claude: UsageState {
        UsageState(
            fiveHour: RateWindow(usedPercentage: 37, resetsAt: now + 3600),
            sevenDay: RateWindow(usedPercentage: 66, resetsAt: now + 86400 * 3))
    }

    var codexOne: CodexState {
        CodexState(windows: [CodexWindow(usedPercentage: 2, resetsAt: now + 500_000, durationMinutes: 10080)],
                   fetchedAt: now)
    }

    var codexTwo: CodexState {
        CodexState(
            windows: [
                CodexWindow(usedPercentage: 12, resetsAt: now + 6000, durationMinutes: 300),
                CodexWindow(usedPercentage: 3, resetsAt: now + 500_000, durationMinutes: 10080),
            ],
            fetchedAt: now)
    }

    func text(_ state: UsageState, _ codex: CodexState?) -> String {
        Display.menuBarAccessibilityText(Display.menuBarGroups(state, codex: codex, now: now))
    }

    @Test func Claude_Codeの値がありCodexなしなら今と同じ() {
        let groups = Display.menuBarGroups(claude, codex: nil, now: now)
        #expect(Display.menuBarAccessibilityText(groups) == "5h 37 週 66")
        #expect(width(groups) == 70)
        #expect(Display.showsClaudeCodeWindows(claude, codex: nil, now: now))
    }

    @Test func 両方あれば今と同じ() {
        #expect(text(claude, codexOne) == "5h 37 週 66 Cx 2")
        #expect(width(Display.menuBarGroups(claude, codex: codexOne, now: now)) == 112)
        #expect(text(claude, codexTwo) == "5h 37 週 66 C5h 12 C週 3")
        #expect(width(Display.menuBarGroups(claude, codex: codexTwo, now: now)) == 163)
        #expect(Display.showsClaudeCodeWindows(claude, codex: codexOne, now: now))
    }

    @Test func Claude_Codeの値が無くCodexの枠が1つならCxだけ() {
        let groups = Display.menuBarGroups(UsageState(), codex: codexOne, now: now)
        #expect(Display.menuBarAccessibilityText(groups) == "Cx 2")
        let placed = layout(groups)
        #expect(placed.map(\.segment.text) == ["Cx 2"])
        #expect(placed.first?.x == 0)  // 先頭に隙間を作らない
        #expect(width(groups) == 35)
        #expect(!Display.showsClaudeCodeWindows(UsageState(), codex: codexOne, now: now))
    }

    @Test func Claude_Codeの値が無くCodexの枠が2つならC5hとC週だけ() {
        let groups = Display.menuBarGroups(UsageState(), codex: codexTwo, now: now)
        #expect(Display.menuBarAccessibilityText(groups) == "C5h 12 C週 3")
        let placed = layout(groups)
        #expect(placed.map(\.x) == [0, 46])  // 間は区画の間の隙間（3pt）だけ
        #expect(width(groups) == 86)
    }

    @Test func どちらも無ければ今と同じく5hと週を出す() {
        let groups = Display.menuBarGroups(UsageState(), codex: nil, now: now)
        #expect(Display.menuBarAccessibilityText(groups) == "5h -- 週 --")
        #expect(width(groups) == 70)
        #expect(Display.showsClaudeCodeWindows(UsageState(), codex: nil, now: now))
        // 取得できても枠が無ければ Codex の区画は無いので，5h と週を出す
        let empty = CodexState(windows: [], fetchedAt: now)
        #expect(text(UsageState(), empty) == "5h -- 週 --")
        #expect(Display.showsClaudeCodeWindows(UsageState(), codex: empty, now: now))
    }

    @Test func 後からClaude_Codeの値が取れると区画が増える() {
        var state = UsageState()
        #expect(text(state, codexOne) == "Cx 2")
        state.apply(Snapshot(updatedAt: now, fiveHour: RateWindow(usedPercentage: 5, resetsAt: now + 3600)))
        #expect(Display.hasClaudeCodeValue(state))
        #expect(text(state, codexOne) == "5h 5 週 -- Cx 2")
        #expect(width(Display.menuBarGroups(state, codex: codexOne, now: now)) == 112)
        // 問い合わせで得た値でも同じ
        var probed = UsageState()
        probed.applyProbe(
            Snapshot(sevenDay: RateWindow(usedPercentage: 9, resetsAt: now + 86400)),
            at: now)
        #expect(text(probed, codexOne) == "5h -- 週 9 Cx 2")
    }

    @Test func 起動時に読み戻した値があれば起動直後から5hと週を出す() {
        let latest = Snapshot(updatedAt: now, fiveHour: RateWindow(usedPercentage: 20, resetsAt: now + 3600))
        #expect(text(UsageState.startup(latest: latest, probe: nil), codexOne) == "5h 20 週 -- Cx 2")
        var record = ProbeRecord(startedAt: now - 10)
        record.applyProbe(
            Snapshot(sevenDay: RateWindow(usedPercentage: 40, resetsAt: now + 86400)),
            at: now - 5)
        #expect(text(UsageState.startup(latest: nil, probe: record), codexOne) == "5h -- 週 40 Cx 2")
    }

    @Test func リセット時刻を過ぎた値も値があるとみなす() {
        let reset = UsageState(
            fiveHour: RateWindow(usedPercentage: 90, resetsAt: now - 10),
            sevenDay: RateWindow(usedPercentage: 80, resetsAt: now - 10))
        #expect(Display.hasClaudeCodeValue(reset))
        #expect(text(reset, codexOne) == "5h 0 週 0 Cx 2")
    }

    @Test func Fableの区画との組み合わせ() {
        var state = claude
        state.modelScopes = [ModelScope(id: "scope-a", usedPercentage: 12, resetsAt: now + 86400, atLimit: false)]
        let groups = Display.menuBarGroups(state, codex: codexOne, now: now)
        #expect(Display.menuBarAccessibilityText(groups) == "5h 37 週 66 Fa 12 Cx 2")
        #expect(width(groups) == 149)
        #expect(width(Display.menuBarGroups(state, codex: nil, now: now)) == 107)
        #expect(width(Display.menuBarGroups(state, codex: codexTwo, now: now)) == 200)
        // Fable の区画は 5h と週の有無にかかわらず，今の規則（値が取れたときだけ）で出る
        var fableOnly = UsageState()
        fableOnly.modelScopes = state.modelScopes
        #expect(text(fableOnly, codexOne) == "Fa 12 Cx 2")
        #expect(text(UsageState(), codexOne) == "Cx 2")
    }

    @Test func latest_jsonにupdated_atだけがあり枠が無ければ値なし() throws {
        let latest = try #require(Snapshot.parse(Data(#"{"updated_at": 1797150000, "rate_limits": {}}"#.utf8)))
        // 起動時に読み戻した場合
        let started = UsageState.startup(latest: latest, probe: nil)
        #expect(started.updatedAt != nil)
        #expect(!Display.hasClaudeCodeValue(started))
        #expect(text(started, codexOne) == "Cx 2")
        #expect(text(started, nil) == "5h -- 週 --")
        // 起動後に取り込んだ場合
        var applied = UsageState()
        applied.apply(latest)
        #expect(applied.lastUpdatedAt != nil)
        #expect(!Display.hasClaudeCodeValue(applied))
        #expect(text(applied, codexOne) == "Cx 2")
        // 問い合わせが成功しても枠が無ければ値なし
        var probed = UsageState()
        probed.applyProbe(Snapshot(), at: now)
        #expect(probed.probedAt != nil)
        #expect(!Display.hasClaudeCodeValue(probed))
        #expect(text(probed, codexOne) == "Cx 2")
    }
}

/// App が使う Core の関数（メニューバーに出すもの，パネルの節の出し分け）．App は結果をそのまま使う．
@Suite struct AppFacingDisplayTests {
    let base = CodexOnlyDisplayTests()
    var now: Double { base.now }

    func content(_ state: UsageState, _ codex: CodexState?) -> Display.MenuBarContent {
        Display.menuBarContent(state, codex: codex, now: now)
    }

    func sections(_ state: UsageState, _ codex: CodexState?) -> Display.PanelSections {
        Display.panelSections(state, codex: codex, now: now)
    }

    @Test func メニューバーの区画と読み上げの文字列() {
        let cases: [(UsageState, CodexState?, [[String]], String)] = [
            (base.claude, nil, [["5h 37", "週 66"], []], "5h 37 週 66"),
            (base.claude, base.codexOne, [["5h 37", "週 66"], ["Cx 2"]], "5h 37 週 66 Cx 2"),
            (base.claude, base.codexTwo, [["5h 37", "週 66"], ["C5h 12", "C週 3"]], "5h 37 週 66 C5h 12 C週 3"),
            (UsageState(), base.codexOne, [[], ["Cx 2"]], "Cx 2"),
            (UsageState(), base.codexTwo, [[], ["C5h 12", "C週 3"]], "C5h 12 C週 3"),
            (UsageState(), nil, [["5h --", "週 --"], []], "5h -- 週 --"),
        ]
        for (state, codex, groups, text) in cases {
            let result = content(state, codex)
            #expect(result.groups.map { $0.map(\.text) } == groups)
            #expect(result.accessibilityText == text)
        }
    }

    @Test func Claude_Codeの値が無くCodexがあればパネルはCodexの節だけ() {
        #expect(sections(UsageState(), base.codexOne)
            == Display.PanelSections(claudeCode: false, codex: true, headings: false))
        #expect(sections(UsageState(), base.codexTwo)
            == Display.PanelSections(claudeCode: false, codex: true, headings: false))
    }

    @Test func 両方あればパネルは見出しと区切り線つきで両方の節() {
        #expect(sections(base.claude, base.codexOne)
            == Display.PanelSections(claudeCode: true, codex: true, headings: true))
        // リセット時刻を過ぎた値も値があるとみなす
        let reset = UsageState(fiveHour: RateWindow(usedPercentage: 90, resetsAt: now - 10))
        #expect(sections(reset, base.codexOne)
            == Display.PanelSections(claudeCode: true, codex: true, headings: true))
    }

    @Test func Codexが無ければパネルはClaude_Codeの節だけで見出しなし() {
        #expect(sections(base.claude, nil) == Display.PanelSections(claudeCode: true, codex: false, headings: false))
        #expect(sections(UsageState(), nil) == Display.PanelSections(claudeCode: true, codex: false, headings: false))
    }

    @Test func Codexを取得できても枠が無ければ両方の節を出す() {
        // メニューバーは 5h -- 週 -- なので，パネルも Claude Code の節を出し，Codex の節には見出しを付ける
        let empty = CodexState(windows: [], fetchedAt: now)
        #expect(content(UsageState(), empty).accessibilityText == "5h -- 週 --")
        #expect(sections(UsageState(), empty) == Display.PanelSections(claudeCode: true, codex: true, headings: true))
    }

    @Test func 後からClaude_Codeの値が取れるとパネルにも節と見出しが加わる() {
        var state = UsageState()
        #expect(sections(state, base.codexOne).claudeCode == false)
        state.apply(Snapshot(updatedAt: now, fiveHour: RateWindow(usedPercentage: 5, resetsAt: now + 3600)))
        #expect(sections(state, base.codexOne) == Display.PanelSections(claudeCode: true, codex: true, headings: true))
        #expect(content(state, base.codexOne).accessibilityText == "5h 5 週 -- Cx 2")
    }
}
