enum LowNotice {
    static let threshold = 80
    private static let sameWindowTolerance: Double = 60

    /// - Parameter lastNotified: その枠で最後に通知した枠の `resets_at`
    static func usedIfDue(_ window: RateWindow, now: Double, lastNotified: Double?) -> Int? {
        // 値が無い枠と，リセット時刻を過ぎた枠（使用率0%扱い）では通知しない
        guard !Display.isReset(window, now: now),
              let used = Display.usedPercent(window, now: now),
              used >= threshold
        else { return nil }
        // 同じ枠（resets_at が60秒を超えて後でなければ同じ枠）では1回だけ
        if let last = lastNotified, window.resetsAt - last <= sameWindowTolerance {
            return nil
        }
        return used
    }
}
