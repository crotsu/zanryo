import Foundation
import Testing
@testable import ZanryoCore

/// メニューバーに出す項目のチェックリストと，Antigravity の区画（"Ag"）の並び，幅，読み上げの文字列．
@Suite struct MenuBarSelectionDisplayTests {
    let base = CodexOnlyDisplayTests()
    var now: Double { base.now }

    /// 区画の幅（メニューバーの文字10ptで測った値．アプリの `GaugeImage.segmentWidth` と同じ）
    static let widths = CodexOnlyDisplayTests.widths.merging(["Ag": 36]) { a, _ in a }

    func layout(_ groups: [[MenuBarSegment]]) -> [Display.PlacedSegment] {
        Display.menuBarLayout(groups, gap: CodexOnlyDisplayTests.gap, groupGap: CodexOnlyDisplayTests.groupGap) {
            Self.widths[$0] ?? 0
        }
    }

    func width(_ groups: [[MenuBarSegment]]) -> Double { Display.menuBarWidth(layout(groups)) }

    /// Claude Code の 5h，週，Fable の値がある
    var claudeWithFable: UsageState {
        var state = base.claude
        state.modelScopes = [ModelScope(id: "scope-a", usedPercentage: 12, resetsAt: now + 86400, atLimit: false)]
        return state
    }

    /// Antigravity の週の枠（2グループ．使用率 19% と 0%）
    var agy: AntigravityState {
        AntigravityState(
            windows: [
                AntigravityWindow(groupName: "Group A", remainingFraction: 0.81, resetsAt: now + 86400 * 3),
                AntigravityWindow(groupName: "Group B", remainingFraction: 1, resetsAt: nil),
            ],
            fetchedAt: now)
    }

    func selection(without items: MenuBarItem...) -> MenuBarSelection {
        MenuBarSelection(shown: Set(MenuBarItem.allCases).subtracting(items))
    }

    func content(
        _ state: UsageState, _ codex: CodexState?, _ agy: AntigravityState?, _ selection: MenuBarSelection = .all
    ) -> Display.MenuBarContent {
        Display.menuBarContent(state, codex: codex, antigravity: agy, selection: selection, now: now)
    }

    @Test func チェックリストの項目と並び() {
        #expect(MenuBarItem.allCases.map(\.title) == ["5h", "週", "Fa", "Cx", "Ag"])
        #expect(MenuBarSelection.all.shown == Set(MenuBarItem.allCases))
    }

    @Test func 全部入りで全部の値があれば5h_週_Fa_Cx_Agの順() {
        let result = content(claudeWithFable, base.codexOne, agy)
        #expect(result.groups.map { $0.map(\.text) } == [["5h 37", "週 66", "Fa 12"], ["Cx 2"], ["Ag 19"]])
        #expect(result.accessibilityText == "5h 37 週 66 Fa 12 Cx 2 Ag 19")
        let placed = layout(result.groups)
        #expect(placed.map(\.x) == [0, 38, 73, 114, 156])
        #expect(width(result.groups) == 192)
        #expect(!result.showsMarker)
    }

    @Test(arguments: [
        (MenuBarItem.fiveHour, "週 66 Fa 12 Cx 2 Ag 19", [0.0, 35, 76, 118], 154.0),
        (.week, "5h 37 Fa 12 Cx 2 Ag 19", [0, 38, 79, 121], 157),
        (.fable, "5h 37 週 66 Cx 2 Ag 19", [0, 38, 77, 119], 155),
        (.codex, "5h 37 週 66 Fa 12 Ag 19", [0, 38, 73, 114], 150),
        (.antigravity, "5h 37 週 66 Fa 12 Cx 2", [0, 38, 73, 114], 149),
    ])
    func 一つずつ外す(item: MenuBarItem, text: String, xs: [Double], total: Double) {
        let result = content(claudeWithFable, base.codexOne, agy, selection(without: item))
        #expect(result.accessibilityText == text)
        #expect(layout(result.groups).map(\.x) == xs)
        #expect(width(result.groups) == total)
        #expect(!result.groups.joined().contains { $0.label == item.title })
    }

    @Test func 全部外すと目印を出す() {
        let none = MenuBarSelection(shown: [])
        let result = content(claudeWithFable, base.codexOne, agy, none)
        #expect(result.groups.allSatisfy { $0.isEmpty })
        #expect(result.showsMarker)
        #expect(result.accessibilityText == Display.markerAccessibilityText)
        #expect(result.accessibilityText == "zanryo 表示する項目なし")
        #expect(width(result.groups) == 0)  // 区画の幅は 0 で，代わりに目印（16pt）を出す
        #expect(Display.markerSize == 16)
        // 値が何も無いときも同じ
        #expect(content(UsageState(), nil, nil, none).showsMarker)
    }

    @Test func 今までの表示は変わらない() {
        // チェックが全部入りで Ag の値が無ければ，今までの関数と同じ結果（まとまりは2つのまま）
        let states = [base.claude, claudeWithFable, UsageState()]
        let codexes: [CodexState?] = [nil, base.codexOne, base.codexTwo]
        for state in states {
            for codex in codexes {
                let old = Display.menuBarContent(state, codex: codex, now: now)
                #expect(content(state, codex, nil) == old)
                #expect(content(state, codex, AntigravityState(windows: [], fetchedAt: now)) == old)
                #expect(old.groups.count == 2)
                #expect(!old.showsMarker)
                #expect(Display.panelSections(state, codex: codex, antigravity: nil, now: now)
                    == Display.panelSections(state, codex: codex, now: now))
            }
        }
        #expect(width(Display.menuBarGroups(base.claude, codex: nil, now: now)) == 70)
        #expect(width(Display.menuBarGroups(base.claude, codex: base.codexOne, now: now)) == 112)
    }

    @Test func Antigravityだけの人はAgだけ() {
        let result = content(UsageState(), nil, agy)
        #expect(result.groups.map { $0.map(\.text) } == [[], [], ["Ag 19"]])
        #expect(result.accessibilityText == "Ag 19")
        #expect(layout(result.groups).map(\.x) == [0])  // 先頭に隙間を作らない
        #expect(width(result.groups) == 36)
        #expect(!Display.showsClaudeCodeWindows(UsageState(), codex: nil, antigravity: agy, now: now))
        #expect(Display.panelSections(UsageState(), codex: nil, antigravity: AntigravityStatus(state: agy), now: now)
            == Display.PanelSections(claudeCode: false, codex: false, headings: false, antigravity: true))
    }

    @Test func CodexとAntigravityの人はCxとAg() {
        let result = content(UsageState(), base.codexOne, agy)
        #expect(result.accessibilityText == "Cx 2 Ag 19")
        #expect(layout(result.groups).map(\.x) == [0, 42])  // まとまりの間は少し広い隙間（7pt）
        #expect(width(result.groups) == 78)
        let two = content(UsageState(), base.codexTwo, agy)
        #expect(two.accessibilityText == "C5h 12 C週 3 Ag 19")
        #expect(width(two.groups) == 129)
        #expect(Display.panelSections(UsageState(), codex: base.codexOne, antigravity: AntigravityStatus(state: agy), now: now)
            == Display.PanelSections(claudeCode: false, codex: true, headings: true, antigravity: true))
    }

    @Test func 全部の人() {
        let result = content(base.claude, base.codexOne, agy)
        #expect(result.accessibilityText == "5h 37 週 66 Cx 2 Ag 19")
        #expect(layout(result.groups).map(\.x) == [0, 38, 77, 119])
        #expect(width(result.groups) == 155)
        #expect(Display.panelSections(base.claude, codex: base.codexOne, antigravity: AntigravityStatus(state: agy), now: now)
            == Display.PanelSections(claudeCode: true, codex: true, headings: true, antigravity: true))
    }

    @Test func Claude_CodeとAntigravityの人() {
        let result = content(base.claude, nil, agy)
        #expect(result.accessibilityText == "5h 37 週 66 Ag 19")
        #expect(layout(result.groups).map(\.x) == [0, 38, 77])  // 空の Codex のまとまりは詰める
        #expect(width(result.groups) == 113)
    }

    @Test func Agの値が無ければ今の規則() {
        // 見つからない，取れていない間は Ag を出さず，5h と週を出す．パネルには Antigravity の節を見出しつきで出す
        let missing = AntigravityStatus(executableMissing: true)
        #expect(content(UsageState(), nil, missing.state).accessibilityText == "5h -- 週 --")
        #expect(content(UsageState(), base.codexOne, missing.state).accessibilityText == "Cx 2")
        #expect(Display.panelSections(UsageState(), codex: nil, antigravity: missing, now: now)
            == Display.PanelSections(claudeCode: true, codex: false, headings: true, antigravity: true))
        #expect(Display.panelSections(base.claude, codex: base.codexOne, antigravity: missing, now: now)
            == Display.PanelSections(claudeCode: true, codex: true, headings: true, antigravity: true))
    }

    @Test func Agのチェックを外すとパネルの節も出さない() {
        // 外している間は App が Antigravity の状態を持たない（nil）
        #expect(Display.panelSections(base.claude, codex: nil, antigravity: nil, now: now)
            == Display.PanelSections(claudeCode: true, codex: false, headings: false, antigravity: false))
    }

    @Test func チェックはパネルの節を変えない() {
        // Cx を外しても，Codex の値で 5h と週を出さない規則とパネルの節は変わらない
        let result = content(UsageState(), base.codexOne, nil, selection(without: .codex))
        #expect(result.showsMarker)
        #expect(Display.panelSections(UsageState(), codex: base.codexOne, now: now).codex)
    }

    @Test func 値が無いときの5hと週のチェック() {
        #expect(content(UsageState(), nil, nil, selection(without: .fiveHour)).accessibilityText == "週 --")
        #expect(width(content(UsageState(), nil, nil, selection(without: .fiveHour)).groups) == 32)
        #expect(content(UsageState(), nil, nil, selection(without: .fiveHour, .week)).showsMarker)
        // 5h と週を外していても，Ag があれば Ag だけ
        #expect(content(UsageState(), nil, agy, selection(without: .fiveHour, .week)).accessibilityText == "Ag 19")
        // Ag を外すと，Ag の値があっても Ag の区画は出さない（App は外すと値も捨てる）
        #expect(content(base.claude, nil, agy, selection(without: .antigravity)).accessibilityText == "5h 37 週 66")
    }

    @Test func Agの色と読み上げは使用率が最も高い枠() {
        var high = agy
        high.windows.append(AntigravityWindow(groupName: "Group C", remainingFraction: 0.2, resetsAt: now + 3600))
        let result = content(base.claude, nil, high)
        #expect(result.groups.last == [MenuBarSegment(label: "Ag", value: "80", used: 80)])
        #expect(result.groups.last?.first?.color == .red)
        #expect(result.accessibilityText == "5h 37 週 66 Ag 80")
        // 3桁でも区画の幅は変わらない
        high.windows.append(AntigravityWindow(groupName: "Group D", remainingFraction: 0, resetsAt: now + 3600))
        let full = content(base.claude, nil, high)
        #expect(full.accessibilityText == "5h 37 週 66 Ag 100")
        #expect(width(full.groups) == 113)
    }
}

/// UserDefaults の代わり（実物に書くと ~/Library/Preferences にファイルが残るため）．
/// 値は UserDefaults と同じく，プロパティリストに書ける形に変換して持つ．
final class FakeDefaults: MenuBarSelectionStore {
    private var values: [String: Data] = [:]

    func object(forKey defaultName: String) -> Any? {
        values[defaultName].flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
    }

    func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value.flatMap {
            try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
        }
    }

    func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
}

/// チェックリストの保存と読み戻し．
@Suite struct MenuBarSelectionStorageTests {
    func withDefaults(_ body: (FakeDefaults) throws -> Void) rethrows {
        try body(FakeDefaults())
    }

    @Test func 初めての起動では全部入り() {
        withDefaults { defaults in
            #expect(MenuBarSelection.load(from: defaults) == .all)
        }
    }

    @Test func 保存して読み戻す() {
        withDefaults { defaults in
            var selection = MenuBarSelection.load(from: defaults)
            selection.toggle(.antigravity)
            selection.toggle(.fiveHour)
            selection.save(to: defaults)
            #expect(defaults.stringArray(forKey: MenuBarSelection.defaultsKey) == ["fiveHour", "antigravity"])
            let restored = MenuBarSelection.load(from: defaults)
            #expect(restored == selection)
            #expect(restored.shown == [.week, .fable, .codex])
            // 入れ直すと全部入りに戻る
            var again = restored
            again.toggle(.antigravity)
            again.toggle(.fiveHour)
            again.save(to: defaults)
            #expect(MenuBarSelection.load(from: defaults) == .all)
            // 全部外す
            MenuBarSelection(shown: []).save(to: defaults)
            #expect(MenuBarSelection.load(from: defaults).shown.isEmpty)
        }
    }

    @Test func 壊れた値と知らない名前は無視する() {
        withDefaults { defaults in
            defaults.set("fiveHour", forKey: MenuBarSelection.defaultsKey)
            #expect(MenuBarSelection.load(from: defaults) == .all)
            defaults.set(["unknown", 3, "codex"], forKey: MenuBarSelection.defaultsKey)
            #expect(MenuBarSelection.load(from: defaults).shown == Set(MenuBarItem.allCases).subtracting([.codex]))
        }
    }
}
