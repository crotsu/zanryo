import Foundation

/// 1つの枠（5時間枠または週枠）の値．
public struct RateWindow: Equatable, Sendable {
    /// 使用率（0〜100）
    public var usedPercentage: Double
    /// リセット時刻（Unix秒）
    public var resetsAt: Double

    public init(usedPercentage: Double, resetsAt: Double) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}
