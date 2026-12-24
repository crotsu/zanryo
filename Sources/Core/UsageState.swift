import Foundation

/// アプリが保持する値．枠ごとに採用規則（仕様書 6.1）を適用する．
public struct UsageState: Equatable, Sendable {
    public var fiveHour: RateWindow?
    public var sevenDay: RateWindow?
    /// これまでに読んだ `updated_at` のうち最も新しいもの
    public var updatedAt: Double?
    /// 問い合わせ（仕様書 6.5）が最後に成功した（値を読み取れた）時刻
    public var probedAt: Double?

    /// 最終更新時刻．ステータスライン由来（`updatedAt`）と問い合わせ由来（`probedAt`）の新しい方．
    public var lastUpdatedAt: Double? {
        [updatedAt, probedAt].compactMap { $0 }.max()
    }

    /// `resets_at` を同じ枠とみなす差（秒）
    public static let sameWindowTolerance: Double = 60

    public init(fiveHour: RateWindow? = nil, sevenDay: RateWindow? = nil, updatedAt: Double? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.updatedAt = updatedAt
    }

    /// 起動時の値．枠ごとに，`latest.json` の `updated_at` と問い合わせの成功時刻のうち新しい方の記録の値を使う
    /// （その枠が無ければ他方の値）．採用規則を使わないのは，アカウントの切り替えやリセット時刻の前倒しで
    /// リセット時刻が前になった新しい値を，「古い枠」として無視しないため．起動後の取り込みは採用規則による．
    /// 時刻の無い記録は最も古いものとして扱う．同じ時刻なら `latest.json` を使う．
    public static func startup(latest: Snapshot?, probe: ProbeRecord?) -> UsageState {
        let probeValues = probe?.succeededAt == nil ? nil : probe?.values
        let latestFirst = (latest?.updatedAt ?? -.infinity) >= (probe?.succeededAt ?? -.infinity)
        func pick(_ a: RateWindow?, _ b: RateWindow?) -> RateWindow? {
            latestFirst ? (a ?? b) : (b ?? a)
        }
        var state = UsageState(
            fiveHour: pick(latest?.fiveHour, probeValues?.fiveHour),
            sevenDay: pick(latest?.sevenDay, probeValues?.sevenDay),
            updatedAt: latest?.updatedAt)
        state.probedAt = probeValues == nil ? nil : probe?.succeededAt
        return state
    }

    public mutating func apply(_ snapshot: Snapshot) {
        fiveHour = Self.adopt(held: fiveHour, new: snapshot.fiveHour)
        sevenDay = Self.adopt(held: sevenDay, new: snapshot.sevenDay)
        if let new = snapshot.updatedAt {
            updatedAt = max(updatedAt ?? new, new)
        }
    }

    /// 問い合わせで得た値を，ステータスライン由来の値と同じ採用規則で取り込む．
    /// - Parameter time: 問い合わせが成功した時刻
    public mutating func applyProbe(_ snapshot: Snapshot, at time: Double) {
        fiveHour = Self.adopt(held: fiveHour, new: snapshot.fiveHour)
        sevenDay = Self.adopt(held: sevenDay, new: snapshot.sevenDay)
        probedAt = max(probedAt ?? time, time)
    }

    /// 採用規則．保持値と新しい値から，保持すべき値を返す．
    public static func adopt(held: RateWindow?, new: RateWindow?) -> RateWindow? {
        guard let new else { return held }   // 新しい値にその枠が無い: 維持
        guard let held else { return new }   // 保持値が無い: 採用
        let diff = new.resetsAt - held.resetsAt
        if diff > sameWindowTolerance { return new }    // 新しい枠: 採用
        if diff < -sameWindowTolerance { return held }  // 古い枠: 無視
        // 同じ枠: 使用率の大きい方
        return new.usedPercentage > held.usedPercentage ? new : held
    }
}
