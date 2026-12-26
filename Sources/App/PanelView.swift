import SwiftUI
import ZanryoCore

/// メニューバーの項目をクリックしたときに出す詳細．
struct PanelView: View {
    @ObservedObject var model: Model

    var body: some View {
        let state = model.state
        let now = model.now
        // 節と見出しの出し分けは Core の `Display.panelSections` が決める（メニューバーで 5h と週を出さないときは，
        // Claude Code の節と見出しを出さず，Codex の節だけを出す）
        let sections = Display.panelSections(state, codex: model.codex, antigravity: model.antigravity, now: now)
        VStack(alignment: .leading, spacing: 12) {
            if sections.claudeCode {
                // 両方の節を出すときだけ，どちらの値かが分かるよう見出しを付ける
                if sections.headings {
                    SectionHeading(title: "Claude Code")
                }
                WindowSection(title: "5時間枠", window: state.fiveHour, now: now, resetText: Display.timeText)
                VStack(alignment: .leading, spacing: 4) {
                    WindowSection(title: "週枠", window: state.sevenDay, now: now, resetText: Display.dateTimeText)
                    PaceLine(window: state.sevenDay, now: now)
                }
                // モデル専用の枠（問い合わせで値が取れたときだけ）．1つなら Fable の枠とみなし，
                // 2つ以上ならどれが Fable か分からないため，枠のIDを付けて並べる
                if let scopes = state.modelScopes {
                    ForEach(scopes, id: \.id) { scope in
                        ModelScopeSection(
                            title: scopes.count == 1 ? "Fable枠" : "モデル専用枠 \(scope.id)", scope: scope, now: now)
                    }
                }
                UpdatedLine(updatedAt: state.lastUpdatedAt, now: now)
            }
            if sections.codex, let codex = model.codex {
                if sections.headings {
                    // 区切り線は，上に節があるときだけ
                    if sections.claudeCode { Divider() }
                    SectionHeading(title: "Codex")
                }
                ForEach(Array(codex.windows.enumerated()), id: \.offset) { _, item in
                    CodexWindowSection(item: item, now: now)
                }
                UpdatedLine(updatedAt: codex.fetchedAt, now: now)
            }
            // Antigravity の節（「Ag」にチェックが入っているときだけ）．グループごとに週の枠を出す
            if sections.antigravity, let status = model.antigravity {
                if sections.headings {
                    if sections.claudeCode || sections.codex { Divider() }
                    SectionHeading(title: "Antigravity")
                }
                let windows = status.state?.windows ?? []
                ForEach(Array(windows.enumerated()), id: \.offset) { index, item in
                    AntigravityWindowSection(title: Antigravity.groupTitle(item, index: index), item: item, now: now)
                }
                if let text = Antigravity.statusText(status) {
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                if let state = status.state {
                    UpdatedLine(updatedAt: state.fetchedAt, now: now)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 260, alignment: .leading)
    }

}

/// 節の見出し（"Claude Code"，"Codex"）．
private struct SectionHeading: View {
    let title: String

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// Codex の1つの枠．週枠には消費ペースも出す．
private struct CodexWindowSection: View {
    let item: CodexWindow
    let now: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WindowSection(title: item.kind.name, window: item.window, now: now, resetText: resetText)
            if item.kind == .week {
                PaceLine(window: item.window, now: now)
            }
        }
    }

    /// 1日以上の枠はリセット時刻を日付つきで出す．
    private func resetText(_ unix: Double, _ timeZone: TimeZone) -> String {
        item.kind.showsDate
            ? Display.dateTimeText(unix, timeZone: timeZone) : Display.timeText(unix, timeZone: timeZone)
    }
}

/// Antigravity の1つのグループの週の枠．リセット時刻が未定の枠もある．
private struct AntigravityWindowSection: View {
    let title: String
    let item: AntigravityWindow
    let now: Double

    var body: some View {
        let used = item.usedPercent(now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Text("週 使用率 \(Display.percentText(used))").monospacedDigit()
            }
            GaugeBar(used: used, atLimit: false)
            Text(Antigravity.resetText(item, now: now)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// モデル専用の枠（Fable の枠など）．枠の長さが分からないため，リセット時刻は日付つきで出す．
private struct ModelScopeSection: View {
    let title: String
    let scope: ModelScope
    let now: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WindowSection(
                title: title, window: scope.window, now: now, resetText: Display.dateTimeText,
                atLimit: scope.isAtLimit(now: now))
            if scope.isAtLimit(now: now) {
                Text("上限に達しています").font(.callout).foregroundStyle(.red)
            }
        }
    }
}

/// 週の消費ペース．値が無い，またはリセット済みのときは何も出さない．
private struct PaceLine: View {
    let window: RateWindow?
    let now: Double

    var body: some View {
        if let pace = Display.weeklyPace(window, now: now) {
            Text("ペース: \(pace.grade.mark) \(pace.text)")
                .font(.callout)
                .foregroundStyle(color(for: pace.grade))
        }
    }

    private func color(for grade: PaceGrade) -> Color {
        switch grade {
        case .good: .green
        case .tight: .yellow
        case .bad: .red
        }
    }
}

/// 最終更新時刻と経過時間．
private struct UpdatedLine: View {
    let updatedAt: Double?
    let now: Double

    var body: some View {
        Group {
            if let updatedAt {
                Text("最終更新 \(Display.timeText(updatedAt))（\(Display.elapsedText(since: updatedAt, now: now))）")
            } else {
                Text("最終更新 --")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct WindowSection: View {
    let title: String
    let window: RateWindow?
    let now: Double
    let resetText: (Double, TimeZone) -> String
    /// 上限に達しているか．true ならバーを赤にする（メニューバーと同じ）
    var atLimit = false

    var body: some View {
        let used = Display.usedPercent(window, now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("使用率 \(Display.percentText(used))").monospacedDigit()
            }
            GaugeBar(used: used, atLimit: atLimit)
            Group {
                if let window {
                    if Display.isReset(window, now: now) {
                        Text("リセット済み")
                    } else {
                        Text("リセットまで \(Display.remainingTimeText(resetsAt: window.resetsAt, now: now))（\(resetText(window.resetsAt, .current))）")
                    }
                } else {
                    Text("値をまだ受け取っていません")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// パネルの使用率バー．ProgressView はメニューの中で色が付かないことがあるため，自前で描く．
private struct GaugeBar: View {
    let used: Int?
    let atLimit: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                // 色はメニューバーのバーと同じ（使用率50%以下は緑，75%以下は黄，それを超えると赤）
                if let color = atLimit ? .red : Display.gaugeColor(used: used) {
                    Capsule().fill(Color(nsColor: GaugePalette.fill(color)))
                        .frame(width: Display.gaugeFillWidth(used: used, width: geometry.size.width))
                }
            }
        }
        .frame(height: 6)
    }
}
