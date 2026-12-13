import Foundation

/// 色の段階．
public enum Level: Equatable, Sendable {
    case normal    // 標準の色
    case warning   // 黄
    case critical  // 赤
}

/// 週の消費ペースの判定．
public enum PaceGrade: Equatable, Sendable {
    case good  // ○ 1日 12% 以上使える
    case tight // △ 1日 6〜12%
    case bad   // × 1日 6% 未満

    public var mark: String {
        switch self {
        case .good: "○"
        case .tight: "△"
        case .bad: "×"
        }
    }
}

public struct Pace: Equatable, Sendable {
    public var grade: PaceGrade
    /// 表示する文（例: "1日18%使える"，"残り8%"）
    public var text: String
}

/// メニューバーに出す1枠分の表示．
public struct MenuBarSegment: Equatable, Sendable {
    public var text: String
    public var level: Level
}

public enum Display {
    // MARK: 残量

    /// 残量（整数%）．値が無い枠は nil，リセット時刻を過ぎた枠は 100．
    public static func remainingPercent(_ window: RateWindow?, now: Double) -> Int? {
        guard let window else { return nil }
        if isReset(window, now: now) { return 100 }
        return Int(clampedRest(window).rounded())
    }

    public static func isReset(_ window: RateWindow, now: Double) -> Bool {
        now >= window.resetsAt
    }

    public static func percentText(_ remaining: Int?) -> String {
        remaining.map { "\($0)%" } ?? "--"
    }

    /// 残量 0〜1（バー用）．値が無い枠は 0．
    public static func remainingFraction(_ window: RateWindow?, now: Double) -> Double {
        Double(remainingPercent(window, now: now) ?? 0) / 100
    }

    /// 赤にする残量（%）．通知のしきい値にも使う．
    public static let criticalThreshold = 20
    /// 黄にする残量（%）
    public static let warningThreshold = 50

    /// 色の段階．残量20%以下は赤，50%以下は黄．
    public static func level(remaining: Int?) -> Level {
        guard let remaining else { return .normal }
        if remaining <= criticalThreshold { return .critical }
        if remaining <= warningThreshold { return .warning }
        return .normal
    }

    // MARK: メニューバー

    public static func menuBarSegments(_ state: UsageState, now: Double) -> [MenuBarSegment] {
        [("5h", state.fiveHour), ("週", state.sevenDay)].map { label, window in
            let remaining = remainingPercent(window, now: now)
            return MenuBarSegment(text: "\(label) \(percentText(remaining))", level: level(remaining: remaining))
        }
    }

    // MARK: 時間

    /// リセットまでの時間．1日以上は "3d05h"，それ未満は "1h42m"，過ぎていれば "リセット済み"．
    public static func remainingTimeText(resetsAt: Double, now: Double) -> String {
        let diff = resetsAt - now
        guard diff > 0 else { return "リセット済み" }
        let seconds = Int(min(diff, 1e12))
        if seconds >= 86400 {
            return String(format: "%dd%02dh", seconds / 86400, (seconds % 86400) / 3600)
        }
        return String(format: "%dh%02dm", seconds / 3600, (seconds % 3600) / 60)
    }

    /// 最終更新からの経過時間．
    public static func elapsedText(since: Double, now: Double) -> String {
        let seconds = Int(min(max(now - since, 0), 1e12))
        if seconds < 60 { return "1分未満" }
        if seconds < 3600 { return "\(seconds / 60)分前" }
        if seconds < 86400 { return "\(seconds / 3600)時間前" }
        return "\(seconds / 86400)日前"
    }

    /// 時刻（例: "15:30"）
    public static func timeText(_ unix: Double, timeZone: TimeZone = .current) -> String {
        format(unix, "HH:mm", timeZone)
    }

    /// 日時（例: "12/17(木) 09:00"）
    public static func dateTimeText(_ unix: Double, timeZone: TimeZone = .current) -> String {
        format(unix, "M/d(E) HH:mm", timeZone)
    }

    private static func format(_ unix: Double, _ pattern: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: Date(timeIntervalSince1970: unix))
    }

    // MARK: 週の消費ペース

    /// 週の消費ペース（既存のステータスラインと同じ規則）．
    /// 値が無い，またはリセット済みのときは nil．
    public static func weeklyPace(_ window: RateWindow?, now: Double) -> Pace? {
        guard let window, !isReset(window, now: now) else { return nil }
        let left = window.resetsAt - now
        let rest = clampedRest(window)
        let perDay = rest * 86400 / left  // 1日あたり使える量
        let grade: PaceGrade = perDay >= 12 ? .good : perDay >= 6 ? .tight : .bad
        let text = left < 86400
            ? "残り\(Int(rest.rounded()))%"
            : "1日\(Int(min(perDay, 100).rounded()))%使える"
        return Pace(grade: grade, text: text)
    }

    private static func clampedRest(_ window: RateWindow) -> Double {
        min(max(100 - window.usedPercentage, 0), 100)
    }
}
