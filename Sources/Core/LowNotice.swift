import Foundation

/// 枠の種類．
public enum WindowKind: String, CaseIterable, Sendable {
    case fiveHour
    case sevenDay
    /// Fable の枠（モデル専用の枠がちょうど1つのとき．仕様書 6.7）
    case fable
}

/// 使用率が高くなったことを知らせる通知1件．
public struct LowNotice: Equatable, Sendable {
    public var kind: WindowKind
    /// 通知の対象になった枠のリセット時刻（通知済みの記録に使う）
    public var resetsAt: Double
    public var title: String
    public var body: String

    /// 通知するしきい値（使用率%）．これ以上で通知する．バーの色のしきい値とは独立している．
    public static let threshold = 80

    /// いま出すべき通知を返す．
    /// - Parameters:
    ///   - enabled: 「使用率が高いときに通知」の切り替え
    ///   - notified: 枠ごとの，最後に通知した枠の `resets_at`
    public static func pending(
        state: UsageState, now: Double, enabled: Bool, notified: [WindowKind: Double]
    ) -> [LowNotice] {
        guard enabled else { return [] }
        return WindowKind.allCases.compactMap { kind in
            let window: RateWindow? = switch kind {
            case .fiveHour: state.fiveHour
            case .sevenDay: state.sevenDay
            case .fable: ModelScope.fable(state.modelScopes)?.window
            }
            guard let window, let used = usedIfDue(window, now: now, lastNotified: notified[kind])
            else { return nil }
            let title = switch kind {
            case .fiveHour: "5時間枠の使用率が\(threshold)%を超えました"
            case .sevenDay: "週枠の使用率が\(threshold)%を超えました"
            // 枠の長さが分からないため「週枠」などとは書かない
            case .fable: "Fableの枠の使用率が\(threshold)%を超えました"
            }
            let time = Display.remainingTimeText(resetsAt: window.resetsAt, now: now)
            return LowNotice(
                kind: kind, resetsAt: window.resetsAt, title: title,
                body: "使用率 \(Display.percentText(used))．リセットまで \(time)")
        }
    }

    /// 1つの枠について，いま通知すべきなら使用率（整数%）を返す（Claude Code と Codex で共通の規則）．
    /// - Parameter lastNotified: その枠で最後に通知した枠の `resets_at`
    static func usedIfDue(_ window: RateWindow, now: Double, lastNotified: Double?) -> Int? {
        // 値が無い枠と，リセット時刻を過ぎた枠（使用率0%扱い）では通知しない
        guard !Display.isReset(window, now: now),
              let used = Display.usedPercent(window, now: now),
              used >= threshold
        else { return nil }
        // 同じ枠（採用規則と同じく，resets_at が60秒を超えて後でなければ同じ枠）では1回だけ
        if let last = lastNotified, window.resetsAt - last <= UsageState.sameWindowTolerance {
            return nil
        }
        return used
    }
}
