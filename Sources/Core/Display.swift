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

    /// Claude Code の値（5時間枠か週枠の少なくとも一方）があるか．`latest.json`，`probe.json` から読み戻した値，
    /// 問い合わせで得た値のどれでもよい．リセット時刻を過ぎた値（0 と出すもの）も含む．
    public static func hasClaudeCodeValue(_ state: UsageState) -> Bool {
        state.fiveHour != nil || state.sevenDay != nil
    }

    /// メニューバーに 5h と週の区画を出すか．Claude Code の値が無く，Codex か Antigravity の区画が1つ以上あるときだけ出さない
    /// （Codex や Antigravity だけを使う人に意味のない `5h -- 週 --` を見せないため）．どれも無いときは，項目が空にならないよう出す．
    /// 判定は取れた値だけで決め，チェックリストの選びは見ない（「Ag」を外している間は Antigravity の値を持たないので，数えない）．
    /// パネルで Claude Code の節を出すかも，これに合わせる．
    public static func showsClaudeCodeWindows(
        _ state: UsageState, codex: CodexState?, antigravity: AntigravityState? = nil, now: Double
    ) -> Bool {
        hasClaudeCodeValue(state)
            || (Codex.menuBarSegments(codex, now: now).isEmpty && Antigravity.menuBarSegments(antigravity, now: now).isEmpty)
    }

    /// メニューバーに出す区画のまとまり（Claude Code の区画，Codex の区画，Antigravity の区画の順）．空のまとまりは描くときに詰める．
    /// Antigravity のまとまりは，区画があるときだけ足す．
    /// 5h と週を出さないときも，Fable の区画は今の規則（値が取れたときだけ）で Claude Code のまとまりに残す．
    /// チェックの外れている項目の区画は出さない（「Cx」を外すと，Codex の区画をすべて出さない）．
    /// チェックが入っていても，今の規則で出さない区画（値の無い Fa，Cx，Ag など）は出さない．
    public static func menuBarGroups(
        _ state: UsageState, codex: CodexState?, antigravity: AntigravityState? = nil,
        selection: MenuBarSelection = .all, now: Double
    ) -> [[MenuBarSegment]] {
        var claude: [MenuBarSegment] = []
        if showsClaudeCodeWindows(state, codex: codex, antigravity: antigravity, now: now) {
            for (item, label, window) in [(MenuBarItem.fiveHour, "5h", state.fiveHour), (.week, "週", state.sevenDay)]
            where selection.contains(item) {
                let used = usedPercent(window, now: now)
                claude.append(MenuBarSegment(label: label, value: menuBarValueText(used), used: used))
            }
        }
        if selection.contains(.fable) {
            claude += ModelScope.menuBarSegments(state.modelScopes, now: now)
        }
        var groups = [claude, selection.contains(.codex) ? Codex.menuBarSegments(codex, now: now) : []]
        // Antigravity のまとまりは区画があるときだけ足す（無いときは今までと同じ2つのまとまりのまま）
        let agy = selection.contains(.antigravity) ? Antigravity.menuBarSegments(antigravity, now: now) : []
        if !agy.isEmpty { groups.append(agy) }
        return groups
    }

    /// 読み上げの文字列．メニューバーに出す区画を左から並べる（例: "5h 37 週 66 Cx 2"）．
    /// 区画が1つも無い（目印を出す）ときは `markerAccessibilityText`．
    public static func menuBarAccessibilityText(_ groups: [[MenuBarSegment]]) -> String {
        let segments = groups.joined()
        return segments.isEmpty ? markerAccessibilityText : segments.map(\.text).joined(separator: " ")
    }

    /// 出す区画が1つも無いとき（チェックをすべて外したときなど）の目印の読み上げ
    public static let markerAccessibilityText = "zanryo 表示する項目なし"
    /// 目印の大きさ（幅と高さ．区画の高さと同じ）
    public static let markerSize: Double = 16

    /// メニューバーに出すもの一式．App はこれをそのまま描き，読み上げに使う．
    public struct MenuBarContent: Equatable, Sendable {
        /// 区画のまとまり（Claude Code の区画，Codex の区画，Antigravity の区画の順）．空のまとまりは描くときに詰める
        public var groups: [[MenuBarSegment]]
        /// 読み上げの文字列（出す区画を左から並べたもの）
        public var accessibilityText: String
        /// 出す区画が1つも無く，代わりに目印を出すか（項目が消えたり押せなくなったりしないようにする）
        public var showsMarker: Bool { groups.allSatisfy(\.isEmpty) }
    }

    /// メニューバーに出すもの（区画のまとまりと読み上げの文字列）．
    public static func menuBarContent(
        _ state: UsageState, codex: CodexState?, antigravity: AntigravityState? = nil,
        selection: MenuBarSelection = .all, now: Double
    ) -> MenuBarContent {
        let groups = menuBarGroups(state, codex: codex, antigravity: antigravity, selection: selection, now: now)
        return MenuBarContent(groups: groups, accessibilityText: menuBarAccessibilityText(groups))
    }

    /// パネルに出す節と見出し．App はこれに従って節を並べる．
    public struct PanelSections: Equatable, Sendable {
        /// Claude Code の節（5時間枠，週枠，ペース，Fable 枠，最終更新時刻）を出すか
        public var claudeCode: Bool
        /// Codex の節を出すか（取得できているとき）
        public var codex: Bool
        /// 見出し（「Claude Code」「Codex」「Antigravity」）と，節の間の区切り線を出すか（2つ以上の節を出すときだけ）
        public var headings: Bool
        /// Antigravity の節を出すか（「Ag」にチェックが入っているとき．取れていない，見つからないときも出す）
        public var antigravity: Bool = false

        public init(claudeCode: Bool, codex: Bool, headings: Bool, antigravity: Bool = false) {
            self.claudeCode = claudeCode
            self.codex = codex
            self.headings = headings
            self.antigravity = antigravity
        }
    }

    /// パネルの節の出し分け．メニューバーで 5h と週を出さないとき（Claude Code の値が無く，Codex か Antigravity の区画があるとき）は，
    /// Claude Code の節を出さない．Antigravity の節は「Ag」にチェックが入っているとき（`antigravity` が nil でないとき）だけ出す．
    /// 節が1つだけなら見出しを付けない．チェックリストのほかの項目は，パネルの節を変えない．
    public static func panelSections(
        _ state: UsageState, codex: CodexState?, antigravity: AntigravityStatus? = nil, now: Double
    ) -> PanelSections {
        let claudeCode = showsClaudeCodeWindows(state, codex: codex, antigravity: antigravity?.state, now: now)
        let hasCodex = codex != nil
        let hasAntigravity = antigravity != nil
        let count = [claudeCode, hasCodex, hasAntigravity].filter { $0 }.count
        return PanelSections(claudeCode: claudeCode, codex: hasCodex, headings: count >= 2, antigravity: hasAntigravity)
    }

    /// メニューバーに並べた1区画の位置（左端）と幅．
    public struct PlacedSegment: Equatable, Sendable {
        public var segment: MenuBarSegment
        public var x: Double
        public var width: Double
    }

    /// 区画を左から並べたときの位置．まとまりの中は `gap`，まとまりの間は `groupGap` を空ける．
    /// 空のまとまりは詰める（先頭のまとまりが空なら，次のまとまりを左端から並べ，まとまりの間の隙間も空けない）．
    /// - Parameter segmentWidth: 枠の名前から区画の幅を返す関数（文字の幅は描く側が測る）
    public static func menuBarLayout(
        _ groups: [[MenuBarSegment]], gap: Double, groupGap: Double, segmentWidth: (String) -> Double
    ) -> [PlacedSegment] {
        var result: [PlacedSegment] = []
        var x = 0.0
        for group in groups where !group.isEmpty {
            if !result.isEmpty { x += groupGap - gap }
            for segment in group {
                let width = segmentWidth(segment.label)
                result.append(PlacedSegment(segment: segment, x: x, width: width))
                x += width + gap
            }
        }
        return result
    }

    /// 全体の幅（最後の区画の右端）．区画が無ければ 0．
    public static func menuBarWidth(_ layout: [PlacedSegment]) -> Double {
        layout.last.map { $0.x + $0.width } ?? 0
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
