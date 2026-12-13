import Foundation

/// 使用率バーの色．
public enum GaugeColor: Equatable, Sendable {
    case green   // 使用率50%以下
    case yellow  // 使用率50%超〜75%以下
    case red     // 使用率75%超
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
    /// 使用率の文字（"37%"，"--"）
    public var value: String
    /// 使用率（整数%）．値が無い枠は nil
    public var used: Int?

    /// 読み上げなどに使う1行の文字列（例: "5h 37%"）
    public var text: String { "\(label) \(value)" }
    /// バーの色．値が無い枠は nil（バーなし）
    public var color: GaugeColor? { Display.gaugeColor(used: used) }
    /// バーを塗る割合 0〜1
    public var fillFraction: Double { Display.gaugeFraction(used: used) }
}

public enum Display {
    // MARK: 使用率

    /// 使用率（整数%，100%のうち何%使ったか）．値が無い枠は nil，リセット時刻を過ぎた枠は 0．
    public static func usedPercent(_ window: RateWindow?, now: Double) -> Int? {
        guard let window else { return nil }
        if isReset(window, now: now) { return 0 }
        return Int(clampedUsed(window).rounded())
    }

    public static func isReset(_ window: RateWindow, now: Double) -> Bool {
        now >= window.resetsAt
    }

    public static func percentText(_ percent: Int?) -> String {
        percent.map { "\($0)%" } ?? "--"
    }

    // MARK: 使用率バー

    /// 緑の上限（使用率%）．これ以下は緑．
    public static let greenLimit = 50
    /// 黄の上限（使用率%）．緑の上限を超えてこれ以下なら黄，これを超えると赤．
    public static let yellowLimit = 75

    /// バーの色．使用率50%以下は緑，75%以下は黄，それを超えると赤．値が無い枠は nil（バーなし）．
    public static func gaugeColor(used: Int?) -> GaugeColor? {
        guard let used else { return nil }
        if used <= greenLimit { return .green }
        if used <= yellowLimit { return .yellow }
        return .red
    }

    /// バーを塗る割合 0〜1．値が無い枠は 0．
    public static func gaugeFraction(used: Int?) -> Double {
        guard let used else { return 0 }
        return Double(min(max(used, 0), 100)) / 100
    }

    /// バーを塗る幅．区画の幅 `width` のうち，左端から使用率の割合だけ塗る．
    public static func gaugeFillWidth(used: Int?, width: Double) -> Double {
        max(width, 0) * gaugeFraction(used: used)
    }

    // MARK: メニューバー

    public static func menuBarSegments(_ state: UsageState, now: Double) -> [MenuBarSegment] {
        [("5h", state.fiveHour), ("週", state.sevenDay)].map { label, window in
            let used = usedPercent(window, now: now)
            return MenuBarSegment(label: label, value: percentText(used), used: used)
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

    private static func clampedUsed(_ window: RateWindow) -> Double {
        min(max(window.usedPercentage, 0), 100)
    }

    private static func clampedRest(_ window: RateWindow) -> Double {
        100 - clampedUsed(window)
    }
}
