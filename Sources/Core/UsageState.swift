import Foundation

/// アプリが保持する値．枠ごとに採用規則（仕様書 6.1）を適用する．
public struct UsageState: Equatable, Sendable {
    public var fiveHour: RateWindow?
    public var sevenDay: RateWindow?
    /// モデル専用の枠（仕様書 6.7）．問い合わせからだけ得る．一度も値が取れていなければ nil
    public var modelScopes: [ModelScope]?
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
        // 応答に情報が無ければ今の値を保つ．空なら（契約に枠が無い）消す
        if let scopes = snapshot.modelScopes {
            modelScopes = ModelScope.adopt(held: modelScopes, new: scopes)
        }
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
