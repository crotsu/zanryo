import SwiftUI
import ZanryoCore

/// メニューバーの項目をクリックしたときに出す詳細．
struct PanelView: View {
    @ObservedObject var model: Model

    var body: some View {
        let state = model.state
        let now = model.now
        VStack(alignment: .leading, spacing: 12) {
            WindowSection(title: "5時間枠", window: state.fiveHour, now: now, resetText: Display.timeText)
            VStack(alignment: .leading, spacing: 4) {
                WindowSection(title: "週枠", window: state.sevenDay, now: now, resetText: Display.dateTimeText)
                if let pace = Display.weeklyPace(state.sevenDay, now: now) {
                    Text("ペース: \(pace.grade.mark) \(pace.text)")
                        .font(.callout)
                        .foregroundStyle(color(for: pace.grade))
                }
            }
            Group {
                if let updatedAt = state.lastUpdatedAt {
                    Text("最終更新 \(Display.timeText(updatedAt))（\(Display.elapsedText(since: updatedAt, now: now))）")
                } else {
                    Text("最終更新 --")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 260, alignment: .leading)
    }

    private func color(for grade: PaceGrade) -> Color {
        switch grade {
        case .good: .green
        case .tight: .yellow
        case .bad: .red
        }
    }
}

private struct WindowSection: View {
    let title: String
    let window: RateWindow?
    let now: Double
    let resetText: (Double, TimeZone) -> String

    var body: some View {
        let remaining = Display.remainingPercent(window, now: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("残り \(Display.percentText(remaining))").monospacedDigit()
            }
            // ProgressView はメニューの中で色が付かないことがあるため，自前で描く．
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint(Display.level(remaining: remaining)))
                        .frame(width: geometry.size.width * Display.remainingFraction(window, now: now))
                }
            }
            .frame(height: 6)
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

    private func tint(_ level: Level) -> Color {
        switch level {
        case .normal: .accentColor
        case .warning: .yellow
        case .critical: .red
        }
    }
}
