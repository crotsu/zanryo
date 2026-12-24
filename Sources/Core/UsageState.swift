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
    /// 起動時の値（`startup`）を作るときに考慮した `latest.json` の記録．これと同じ記録（`updated_at` と各枠の値が
    /// すべて同じ）は `apply` で取り込み直さない（起動直後や1分ごとの読み直しで，選んだ値を採用規則で古い値に戻さないため）．
    /// 違う記録を取り込んだら消す．時刻では比べないので，未来の `updated_at`，同じ秒に書かれた別の内容，
    /// `updated_at` の無い記録も扱える
    public var startupLatest: Snapshot?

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

    /// 起動時の値．枠ごとに，`latest.json` の `updated_at` と，問い合わせでその枠の値を得た時刻のうち
    /// 新しい方の記録の値を使う（その記録にその枠が無ければ他方の値）．採用規則を使わないのは，
    /// アカウントの切り替えやリセット時刻の前倒しでリセット時刻が前になった新しい値を，「古い枠」として無視しないため．
    /// 起動後の取り込みは採用規則による．時刻の無い記録は最も古いものとして扱う．同じ時刻なら `latest.json` を使う．
    /// 成功していない記録（成功時刻が無い）の値は使わない．モデル専用の枠（6.7）は記録の値を使う．
    public static func startup(latest: Snapshot?, probe: ProbeRecord?) -> UsageState {
        let succeeded = probe?.succeededAt != nil
        let latestAt = latest?.updatedAt ?? -.infinity
        func pick(_ fromLatest: RateWindow?, _ fromProbe: RateWindow?, _ probeAt: Double?) -> RateWindow? {
            guard succeeded, let fromProbe, let probeAt else { return fromLatest }
            guard let fromLatest else { return fromProbe }
            return latestAt >= probeAt ? fromLatest : fromProbe
        }
        var state = UsageState(
            fiveHour: pick(latest?.fiveHour, probe?.values.fiveHour, probe?.fiveHourObservedAt),
            sevenDay: pick(latest?.sevenDay, probe?.values.sevenDay, probe?.sevenDayObservedAt),
            updatedAt: latest?.updatedAt)
        state.probedAt = succeeded ? probe?.succeededAt : nil
        // モデル専用の枠は問い合わせからだけ得るため，記録の値をそのまま使う
        state.modelScopes = succeeded ? probe?.modelScopes : nil
        state.startupLatest = latest
        return state
    }

    /// `latest.json` を1回読んだ結果を，採用規則で取り込む．起動時の値を作るときに考慮した記録と同じ記録
    /// （`startupLatest`）は取り込み直さない．
    public mutating func apply(_ snapshot: Snapshot) {
        if let considered = startupLatest {
            if considered == snapshot { return }
            startupLatest = nil
        }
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
