import Foundation

/// 枠の種類．
public enum WindowKind: String, CaseIterable, Sendable {
    case fiveHour
    case sevenDay
}

/// 残量が少なくなったことを知らせる通知1件．
public struct LowNotice: Equatable, Sendable {
    public var kind: WindowKind
    /// 通知の対象になった枠のリセット時刻（通知済みの記録に使う）
    public var resetsAt: Double
    public var title: String
    public var body: String

    /// 通知するしきい値（残量%）．赤色のしきい値と同じ値を使う．
    public static let threshold = Display.criticalThreshold

    /// いま出すべき通知を返す．
    /// - Parameters:
    ///   - enabled: 「残量が少ないときに通知」の切り替え
    ///   - notified: 枠ごとの，最後に通知した枠の `resets_at`
    public static func pending(
        state: UsageState, now: Double, enabled: Bool, notified: [WindowKind: Double]
    ) -> [LowNotice] {
        guard enabled else { return [] }
        return WindowKind.allCases.compactMap { kind in
            let window: RateWindow? = switch kind {
            case .fiveHour: state.fiveHour
            case .sevenDay: state.sevenDay
            }
            // 値が無い枠と，リセット時刻を過ぎた枠（残量100%扱い）では通知しない
            guard let window, !Display.isReset(window, now: now),
                  let remaining = Display.remainingPercent(window, now: now),
                  remaining <= threshold
            else { return nil }
            // 同じ枠（採用規則と同じく，resets_at が60秒を超えて後でなければ同じ枠）では1回だけ
            if let last = notified[kind], window.resetsAt - last <= UsageState.sameWindowTolerance {
                return nil
            }
            let title = switch kind {
            case .fiveHour: "5時間枠の残量が少なくなりました"
            case .sevenDay: "週枠の残量が少なくなりました"
            }
            let time = Display.remainingTimeText(resetsAt: window.resetsAt, now: now)
            return LowNotice(
                kind: kind, resetsAt: window.resetsAt, title: title,
                body: "残り \(Display.percentText(remaining))．リセットまで \(time)")
        }
    }
}
