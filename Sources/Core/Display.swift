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
    /// 枠の名前（"5h"，"週"，"Fa"）
    public var label: String
    /// 使用率の文字．メニューバーでは「%」を省く（"37"，"--"）
    public var value: String
    /// 使用率（整数%）．値が無い枠は nil
    public var used: Int?
    /// 上限に達しているか（モデル専用の枠だけが持つ）．true なら使用率にかかわらずバーを赤にする
    public var atLimit: Bool = false

    /// 読み上げなどに使う1行の文字列（例: "5h 37"．上限に達していれば "Fa 100 上限"）
    public var text: String { atLimit ? "\(label) \(value) 上限" : "\(label) \(value)" }
    /// バーの色．値が無い枠は nil（バーなし）．上限に達していれば赤
    public var color: GaugeColor? { atLimit ? .red : Display.gaugeColor(used: used) }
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

    /// メニューバーに出す使用率の文字．幅を詰めるため「%」を省く（"37"，"--"）．
    public static func menuBarValueText(_ percent: Int?) -> String {
        percent.map { "\($0)" } ?? "--"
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

    /// Claude Code の区画．5時間枠，週枠の順に並べ，Fable の枠（判別できるときだけ）を後ろに足す．
    public static func menuBarSegments(_ state: UsageState, now: Double) -> [MenuBarSegment] {
        [("5h", state.fiveHour), ("週", state.sevenDay)].map { label, window in
            let used = usedPercent(window, now: now)
            return MenuBarSegment(label: label, value: menuBarValueText(used), used: used)
        } + ModelScope.menuBarSegments(state.modelScopes, now: now)
    }

    /// 区画の中での文字の詰め方．
    public struct SegmentFit: Equatable, Sendable {
        /// 区画の左右の余白
        public var padding: Double
        /// 枠の名前と数字の間の隙間
        public var labelGap: Double
        /// 数字の字間に足す量（負の値で詰める）
        public var kern: Double
        /// 数字の文字の大きさの倍率（1 がそのまま）
        public var scale: Double

        public init(padding: Double, labelGap: Double, kern: Double, scale: Double) {
            self.padding = padding
            self.labelGap = labelGap
            self.kern = kern
            self.scale = scale
        }
    }

    /// 区画の幅は2桁の数字に合わせて固定しているため，それより広い数字（100）はそのままでは入らない．
    /// 入らない分を，枠の名前との隙間，左右の余白，数字の字間の順に，それぞれの下限まで詰める．
    /// それでも入らない分だけ，数字の文字を小さくする．入るときは何も変えない．
    /// - Parameters:
    ///   - width: 区画の幅
    ///   - labelWidth: 枠の名前の幅
    ///   - valueWidth: 数字の幅（詰める前）
    ///   - valueLength: 数字の文字数
    ///   - normal: 通常の余白と隙間（`kern` は 0，`scale` は 1）
    ///   - tightest: 詰めてよい下限（`scale` は使わない）
    public static func segmentFit(
        width: Double, labelWidth: Double, valueWidth: Double, valueLength: Int,
        normal: SegmentFit, tightest: SegmentFit
    ) -> SegmentFit {
        var fit = normal
        var over = labelWidth + valueWidth + normal.labelGap + normal.padding * 2 - width
        guard over > 0 else { return fit }

        let gapCut = min(over, max(normal.labelGap - tightest.labelGap, 0))
        fit.labelGap -= gapCut
        over -= gapCut

        let paddingCut = min(over / 2, max(normal.padding - tightest.padding, 0))
        fit.padding -= paddingCut
        over -= paddingCut * 2

        let joints = Double(max(valueLength - 1, 0))
        if joints > 0 {
            let kernCut = min(over / joints, max(normal.kern - tightest.kern, 0))
            fit.kern -= kernCut
            over -= kernCut * joints
        }

        // 残りは文字を小さくして収める（字間は倍率を掛けないので，文字の分だけを縮める）
        if over > 1e-9, valueWidth > 0 {
            fit.scale = max((valueWidth - over) / valueWidth, 0)
        }
        return fit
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
