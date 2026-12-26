import Foundation

/// メニューバーに出す項目（パネルの「メニューバーに表示」のチェックリストの1行）．並びはメニューバーの並びと同じ．
public enum MenuBarItem: String, CaseIterable, Sendable {
    /// Claude Code の5時間枠
    case fiveHour
    /// Claude Code の週枠
    case week
    /// Claude Code の Fable の枠
    case fable
    /// Codex の枠（"Cx"．枠が2つなら "C5h" と "C週" の両方）
    case codex
    /// Antigravity の週の枠
    case antigravity

    /// チェックリストに出す名前（メニューバーの区画の名前と同じ）
    public var title: String {
        switch self {
        case .fiveHour: "5h"
        case .week: "週"
        case .fable: "Fa"
        case .codex: "Cx"
        case .antigravity: "Ag"
        }
    }
}

/// メニューバーに出す項目の選び（チェックの入っている項目）．初めて起動したときは，すべてチェックが入っている．
/// チェックが変えるのはメニューバーに何を出すかだけ．例外は「Ag」で，外すと agy を動かさず，パネルの節も出さない．
public struct MenuBarSelection: Equatable, Sendable {
    /// チェックの入っている項目
    public var shown: Set<MenuBarItem>

    public init(shown: Set<MenuBarItem> = Set(MenuBarItem.allCases)) {
        self.shown = shown
    }

    /// すべてチェックが入っている
    public static let all = MenuBarSelection()

    public func contains(_ item: MenuBarItem) -> Bool { shown.contains(item) }

    public mutating func toggle(_ item: MenuBarItem) {
        if shown.contains(item) { shown.remove(item) } else { shown.insert(item) }
    }

    // MARK: 保存

    /// UserDefaults のキー．チェックの外れている項目を保存する（後の版で項目が増えても，新しい項目は入った状態で始まる）
    public static let defaultsKey = "menuBarHiddenItems"

    /// 保存した値（チェックの外れている項目の名前の配列）から作る．無い，壊れている，知らない名前は無視する．
    public init(hidden stored: Any?) {
        let names = Set((stored as? [Any] ?? []).compactMap { $0 as? String })
        self.init(shown: Set(MenuBarItem.allCases.filter { !names.contains($0.rawValue) }))
    }

    /// 保存する値（チェックの外れている項目の名前．メニューバーの並び）
    public var hiddenNames: [String] {
        MenuBarItem.allCases.filter { !shown.contains($0) }.map(\.rawValue)
    }

    public static func load(from defaults: some MenuBarSelectionStore) -> MenuBarSelection {
        MenuBarSelection(hidden: defaults.object(forKey: defaultsKey))
    }

    public func save(to defaults: some MenuBarSelectionStore) {
        defaults.set(hiddenNames, forKey: Self.defaultsKey)
    }
}

/// チェックリストの保存先（UserDefaults）．テストでは UserDefaults の実物に書かないよう，辞書で代える．
public protocol MenuBarSelectionStore {
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
}

extension UserDefaults: MenuBarSelectionStore {}
