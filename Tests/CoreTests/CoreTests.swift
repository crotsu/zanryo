import Foundation
import Testing
@testable import ZanryoCore

private let now: Double = 1_797_150_000

private func window(_ used: Double, _ resetsIn: Double) -> RateWindow {
    RateWindow(usedPercentage: used, resetsAt: now + resetsIn)
}

@Suite struct UsedPercentTests {
    @Test func 使用率は四捨五入した整数() {
        #expect(Display.usedPercent(window(23.5, 3600), now: now) == 24)
        #expect(Display.usedPercent(window(41.2, 3600), now: now) == 41)
        #expect(Display.usedPercent(window(0, 3600), now: now) == 0)
        #expect(Display.usedPercent(window(100, 3600), now: now) == 100)
    }

    @Test func 範囲外の使用率は0から100に丸める() {
        #expect(Display.usedPercent(window(130, 3600), now: now) == 100)
        #expect(Display.usedPercent(window(-5, 3600), now: now) == 0)
    }

    @Test func リセット時刻を過ぎた枠は使用率0() {
        #expect(Display.usedPercent(window(95, -1), now: now) == 0)
        #expect(Display.usedPercent(window(95, 0), now: now) == 0)
        #expect(Display.usedPercent(window(95, 1), now: now) == 95)
    }

    @Test func 値が無い枠は横線2本で表示する() {
        #expect(Display.usedPercent(nil, now: now) == nil)
        #expect(Display.percentText(nil) == "--")
        #expect(Display.percentText(76) == "76%")
    }

    @Test func メニューバーの数字は百分率の記号を省く() {
        #expect(Display.menuBarValueText(nil) == "--")
        for used in [0, 2, 9, 10, 39, 94, 99, 100] {
            #expect(Display.menuBarValueText(used) == "\(used)")
        }
        // パネルと通知は「%」を付けたまま
        #expect(Display.percentText(100) == "100%")
    }
}

// MARK: - 区画の中の詰め方

@Suite struct SegmentFitTests {
    let normal = Display.SegmentFit(padding: 3, labelGap: 2, kern: 0, scale: 1)
    let tightest = Display.SegmentFit(padding: 1.5, labelGap: 1, kern: -0.5, scale: 1)
    /// 数字1文字の幅
    let digit = 6.0
    let label = 11.0
    /// 区画の幅は2桁の数字に合わせる
    var width: Double { normal.padding * 2 + label + normal.labelGap + digit * 2 }

    func fit(digits: Int, digit: Double? = nil) -> Display.SegmentFit {
        Display.segmentFit(
            width: width, labelWidth: label, valueWidth: (digit ?? self.digit) * Double(digits),
            valueLength: digits, normal: normal, tightest: tightest)
    }

    /// 詰めた後に文字が占める幅
    func used(_ fit: Display.SegmentFit, digits: Int, digit: Double? = nil) -> Double {
        let value = (digit ?? self.digit) * Double(digits)
        return fit.padding * 2 + label + fit.labelGap + value * fit.scale + fit.kern * Double(digits - 1)
    }

    @Test func 二桁までは詰めない() {
        #expect(fit(digits: 2) == normal)
        // 1桁は余るだけで，何も変えない（数字は右寄せ）
        #expect(fit(digits: 1) == normal)
        #expect(used(fit(digits: 1), digits: 1) < width)
    }

    @Test func 百は隙間と余白と字間の順に詰める() {
        // 入らない分は 6．隙間で 1，余白で 3，字間で 1 詰め，残り 1 は文字を小さくする
        let result = fit(digits: 3)
        #expect(result.labelGap == 1)
        #expect(result.padding == 1.5)
        #expect(result.kern == -0.5)
        #expect(abs(result.scale - 17.0 / 18.0) < 1e-9)
        // 区画の幅ちょうどに収まる
        #expect(abs(used(result, digits: 3) - width) < 1e-9)
    }

    @Test func 足りる分だけ詰める() {
        // 幅 30 に入る数字の幅は 11．入らない分が 0.5 なら，隙間だけを 0.5 詰める
        let small = Display.segmentFit(
            width: 30, labelWidth: 11, valueWidth: 11.5, valueLength: 3, normal: normal, tightest: tightest)
        #expect(small == Display.SegmentFit(padding: 3, labelGap: 1.5, kern: 0, scale: 1))
        // 入らない分が 2 なら，隙間を 1，余白を左右 0.5 ずつ詰める
        let middle = Display.segmentFit(
            width: 30, labelWidth: 11, valueWidth: 13, valueLength: 3, normal: normal, tightest: tightest)
        #expect(middle == Display.SegmentFit(padding: 2.5, labelGap: 1, kern: 0, scale: 1))
        // 入らない分が 4.6 なら，字間を 0.3 ずつ詰め，文字は小さくしない
        let kerned = Display.segmentFit(
            width: 30, labelWidth: 11, valueWidth: 15.6, valueLength: 3, normal: normal, tightest: tightest)
        #expect(kerned.padding == 1.5)
        #expect(kerned.labelGap == 1)
        #expect(abs(kerned.kern + 0.3) < 1e-9)
        #expect(kerned.scale == 1)
    }

    @Test func 下限より詰めない() {
        // 数字が広くても，隙間・余白・字間は下限で止まり，残りは文字の大きさで収める
        let result = fit(digits: 3, digit: 9)
        #expect(result.padding == tightest.padding)
        #expect(result.labelGap == tightest.labelGap)
        #expect(result.kern == tightest.kern)
        #expect(result.scale < 1)
        #expect(result.scale > 0)
        #expect(abs(used(result, digits: 3, digit: 9) - width) < 1e-9)
    }
}

// MARK: 使用率バー

@Suite struct GaugeTests {
    @Test func 使用率50以下は緑_75以下は黄_それを超えると赤() {
        #expect(Display.gaugeColor(used: 0) == .green)
        #expect(Display.gaugeColor(used: 49) == .green)
        #expect(Display.gaugeColor(used: 50) == .green)
        #expect(Display.gaugeColor(used: 51) == .yellow)
        #expect(Display.gaugeColor(used: 74) == .yellow)
        #expect(Display.gaugeColor(used: 75) == .yellow)
        #expect(Display.gaugeColor(used: 76) == .red)
        #expect(Display.gaugeColor(used: 99) == .red)
        #expect(Display.gaugeColor(used: 100) == .red)
    }

    @Test func 値が無い枠は色なし() {
        #expect(Display.gaugeColor(used: nil) == nil)
    }

    @Test func 塗る割合は使用率の割合() {
        #expect(Display.gaugeFraction(used: 100) == 1)
        #expect(Display.gaugeFraction(used: 51) == 0.51)
        #expect(Display.gaugeFraction(used: 25) == 0.25)
        #expect(Display.gaugeFraction(used: 0) == 0)
        #expect(Display.gaugeFraction(used: nil) == 0)
        // 範囲外は 0〜1 に収める
        #expect(Display.gaugeFraction(used: 120) == 1)
        #expect(Display.gaugeFraction(used: -5) == 0)
    }

    @Test func 塗る幅は区画の幅に割合を掛けた値() {
        #expect(Display.gaugeFillWidth(used: 100, width: 40) == 40)
        #expect(Display.gaugeFillWidth(used: 50, width: 40) == 20)
        #expect(Display.gaugeFillWidth(used: 25, width: 40) == 10)
        #expect(abs(Display.gaugeFillWidth(used: 51, width: 40) - 20.4) < 1e-9)
        #expect(Display.gaugeFillWidth(used: 0, width: 40) == 0)
        #expect(Display.gaugeFillWidth(used: nil, width: 40) == 0)
        #expect(Display.gaugeFillWidth(used: 50, width: 0) == 0)
        #expect(Display.gaugeFillWidth(used: 50, width: -3) == 0)
    }

    @Test func リセット済みの枠は使用率0で塗りなし() {
        let used = Display.usedPercent(window(90, -1), now: now)
        #expect(used == 0)
        #expect(Display.gaugeColor(used: used) == .green)
        #expect(Display.gaugeFillWidth(used: used, width: 40) == 0)
    }
}

// MARK: 残り時間の整形

@Suite struct TimeTextTests {
    @Test func 一日未満は時間と分() {
        #expect(Display.remainingTimeText(resetsAt: now + 1 * 3600 + 42 * 60, now: now) == "1h42m")
        #expect(Display.remainingTimeText(resetsAt: now + 59, now: now) == "0h00m")
        #expect(Display.remainingTimeText(resetsAt: now + 86399, now: now) == "23h59m")
    }

    @Test func 一日以上は日と時間() {
        #expect(Display.remainingTimeText(resetsAt: now + 3 * 86400 + 5 * 3600, now: now) == "3d05h")
        #expect(Display.remainingTimeText(resetsAt: now + 86400, now: now) == "1d00h")
    }

    @Test func リセット済み() {
        #expect(Display.remainingTimeText(resetsAt: now, now: now) == "リセット済み")
        #expect(Display.remainingTimeText(resetsAt: now - 100, now: now) == "リセット済み")
    }

    @Test func 経過時間() {
        #expect(Display.elapsedText(since: now - 30, now: now) == "1分未満")
        #expect(Display.elapsedText(since: now - 180, now: now) == "3分前")
        #expect(Display.elapsedText(since: now - 2 * 3600, now: now) == "2時間前")
        #expect(Display.elapsedText(since: now - 3 * 86400, now: now) == "3日前")
        #expect(Display.elapsedText(since: now + 30, now: now) == "1分未満")
    }

    @Test func 時刻と日時() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 1797150000 = 2026-12-13 17:20:00 JST（日曜）
        #expect(Display.timeText(now, timeZone: tokyo) == "17:20")
        #expect(Display.dateTimeText(now, timeZone: tokyo) == "12/13(日) 17:20")
    }
}

// MARK: 週の消費ペース

@Suite struct PaceTests {
    @Test func 一日12以上は丸() {
        // 残量48%，残り4日 → 1日12%
        let pace = Display.weeklyPace(window(52, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .good, text: "1日12%使える"))
        #expect(pace?.grade.mark == "○")
    }

    @Test func 一日6以上12未満は三角() {
        // 残量47%，残り4日 → 1日11.75%
        #expect(Display.weeklyPace(window(53, 4 * 86400), now: now)?.grade == .tight)
        // 残量24%，残り4日 → 1日6%
        let pace = Display.weeklyPace(window(76, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .tight, text: "1日6%使える"))
        #expect(pace?.grade.mark == "△")
    }

    @Test func 一日6未満はばつ() {
        // 残量23%，残り4日 → 1日5.75%
        let pace = Display.weeklyPace(window(77, 4 * 86400), now: now)
        #expect(pace == Pace(grade: .bad, text: "1日6%使える"))
        #expect(pace?.grade.mark == "×")
    }

    @Test func 残り一日未満は残量だけを示す() {
        // 残量8%，残り12時間 → 1日あたり16%相当なので○，文は残量
        #expect(Display.weeklyPace(window(92, 12 * 3600), now: now) == Pace(grade: .good, text: "残り8%"))
        #expect(Display.weeklyPace(window(99, 12 * 3600), now: now) == Pace(grade: .bad, text: "残り1%"))
        // ちょうど1日は1日あたりの量を示す
        #expect(Display.weeklyPace(window(92, 86400), now: now) == Pace(grade: .tight, text: "1日8%使える"))
    }

    @Test func 値が無いかリセット済みならペースを出さない() {
        #expect(Display.weeklyPace(nil, now: now) == nil)
        #expect(Display.weeklyPace(window(50, -10), now: now) == nil)
    }
}
