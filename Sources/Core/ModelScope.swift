import Foundation

/// 一部のモデルだけが使う利用枠（モデル専用の枠）の1つ（仕様書 6.7）．
/// 問い合わせの出力の `rate_limit_info.usageScopes` から読む．開発時に観察した契約では，Fable の枠がこれにあたる．
public struct ModelScope: Equatable, Sendable {
    /// 枠のID（`usage_scope`）．意味のない文字列で，モデル名は入っていない
    public var id: String
    public var window: RateWindow
    /// 上限に達しているか（`at_limit`）．使用率が100%未満でも true になりうる
    public var atLimit: Bool

    public init(id: String, usedPercentage: Double, resetsAt: Double, atLimit: Bool) {
        self.id = id
        self.window = RateWindow(usedPercentage: usedPercentage, resetsAt: resetsAt)
        self.atLimit = atLimit
    }

    /// いま上限に達しているとみなすか．リセット時刻を過ぎた枠は上限に達していない扱いにする．
    public func isAtLimit(now: Double) -> Bool {
        atLimit && !Display.isReset(window, now: now)
    }

    // MARK: 読み取り

    /// `usageScopes` の値を読む．読むのは枠のID，`utilization`，`resets_at`，`at_limit` だけ．
    /// - `claimed`（その問い合わせが数えられた枠）と `others`（それ以外の枠．IDごと）の両方を読む．
    /// - `claimed` が無い（null）で `others` が空なら，空の配列を返す（契約にモデル専用の枠が無い）．
    /// - 値が辞書でない，または枠のどれかが壊れている（項目が欠けている，型が合わない）ときは nil を返す
    ///   （どの枠がどれか取り違えないよう，一部だけを使うことはしない）．
    /// 並びは `claimed`，`others` の ID 順．同じ ID が両方にあれば `claimed` を使う．
    public static func parse(_ value: Any?) -> [ModelScope]? {
        guard let root = value as? [String: Any] else { return nil }
        var scopes: [ModelScope] = []

        switch root["claimed"] {
        case nil, is NSNull:
            break
        case let dict as [String: Any]:
            guard let id = dict["usage_scope"] as? String, let scope = scope(id: id, dict) else { return nil }
            scopes.append(scope)
        default:
            return nil
        }

        switch root["others"] {
        case nil, is NSNull:
            break
        case let others as [String: Any]:
            for id in others.keys.sorted() where !scopes.contains(where: { $0.id == id }) {
                guard let scope = scope(id: id, others[id]) else { return nil }
                scopes.append(scope)
            }
        default:
            return nil
        }
        return scopes
    }

    private static func scope(id: String, _ value: Any?) -> ModelScope? {
        guard !id.isEmpty,
              let dict = value as? [String: Any],
              let utilization = Snapshot.number(dict["utilization"]),
              let resets = Snapshot.number(dict["resets_at"])
        else { return nil }
        let atLimit: Bool
        switch dict["at_limit"] {
        case nil, is NSNull:
            atLimit = false
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID():
            atLimit = n.boolValue
        default:
            return nil
        }
        return ModelScope(id: id, usedPercentage: utilization * 100, resetsAt: resets, atLimit: atLimit)
    }

    // MARK: 採用

    /// 問い合わせで得た枠の一覧を，保持している一覧に取り込む．
    /// 応答に含まれる枠を，その時点のモデル専用の枠のすべてとみなし，応答に無い枠は消す．
    /// 同じ ID の枠には，Claude Code の枠と同じ採用規則（`UsageState.adopt`）を適用する．
    /// ただし同じ枠で使用率も同じなら，`at_limit` が新しい方を使う．
    public static func adopt(held: [ModelScope]?, new: [ModelScope]) -> [ModelScope] {
        new.map { scope in
            guard let old = held?.first(where: { $0.id == scope.id }) else { return scope }
            let diff = scope.window.resetsAt - old.window.resetsAt
            if diff > UsageState.sameWindowTolerance { return scope }  // 新しい枠: 採用
            if diff < -UsageState.sameWindowTolerance { return old }   // 古い枠: 無視
            // 同じ枠: 使用率の大きい方（同じなら新しい方）
            return scope.window.usedPercentage >= old.window.usedPercentage ? scope : old
        }
    }

    // MARK: 表示

    /// Fable の枠．モデル専用の枠がちょうど1つのときだけ，それを Fable の枠とみなす．
    /// 2つ以上あるときは，どれが Fable か分からないため nil．
    public static func fable(_ scopes: [ModelScope]?) -> ModelScope? {
        guard let scopes, scopes.count == 1 else { return nil }
        return scopes[0]
    }

    /// メニューバーに出す区画．Fable の枠と判別できるときだけ "Fa" の区画を1つ返す．
    /// 一度も値が取れていない，枠が無い，枠が2つ以上あるときは区画は無い．
    public static func menuBarSegments(_ scopes: [ModelScope]?, now: Double) -> [MenuBarSegment] {
        guard let scope = fable(scopes) else { return [] }
        let used = Display.usedPercent(scope.window, now: now)
        return [MenuBarSegment(
            label: "Fa", value: Display.menuBarValueText(used), used: used, atLimit: scope.isAtLimit(now: now))]
    }
}
