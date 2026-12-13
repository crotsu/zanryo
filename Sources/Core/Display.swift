import Foundation

/// 残量バーの色．
public enum GaugeColor: Equatable, Sendable {
    case green   // 残量50%以上
    case yellow  // 残量25%以上50%未満
    case red     // 残量25%未満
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
    /// 枠の名前（"5h"，"週"）
    public var label: String
    /// 残量の文字（"51%"，"--"）
    public var value: String
    /// 残量（整数%）．値が無い枠は nil
    public var remaining: Int?

    /// 読み上げなどに使う1行の文字列（例: "5h 51%"）
    public var text: String { "\(label) \(value)" }
    /// バーの色．値が無い枠は nil（バーなし）
    public var color: GaugeColor? { Display.gaugeColor(remaining: remaining) }
    /// バーを塗る割合 0〜1
    public var fillFraction: Double { Display.gaugeFraction(remaining: remaining) }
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

    // MARK: 残量バー

    /// 緑にする残量（%）．これ以上は緑．
    public static let greenThreshold = 50
    /// 黄にする残量（%）．これ以上で緑の基準に届かなければ黄，これ未満は赤．
    public static let yellowThreshold = 25

    /// バーの色．残量50%以上は緑，25%以上は黄，それ未満は赤．値が無い枠は nil（バーなし）．
    public static func gaugeColor(remaining: Int?) -> GaugeColor? {
        guard let remaining else { return nil }
        if remaining >= greenThreshold { return .green }
        if remaining >= yellowThreshold { return .yellow }
        return .red
    }

    /// バーを塗る割合 0〜1．値が無い枠は 0．
    public static func gaugeFraction(remaining: Int?) -> Double {
        guard let remaining else { return 0 }
        return Double(min(max(remaining, 0), 100)) / 100
    }

    /// バーを塗る幅．区画の幅 `width` のうち，左端から残量の割合だけ塗る．
    public static func gaugeFillWidth(remaining: Int?, width: Double) -> Double {
        max(width, 0) * gaugeFraction(remaining: remaining)
    }

    // MARK: メニューバー

    public static func menuBarSegments(_ state: UsageState, now: Double) -> [MenuBarSegment] {
        [("5h", state.fiveHour), ("週", state.sevenDay)].map { label, window in
            let remaining = remainingPercent(window, now: now)
            return MenuBarSegment(label: label, value: percentText(remaining), remaining: remaining)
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
