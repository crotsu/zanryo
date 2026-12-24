import Foundation

/// 問い合わせ（仕様書 6.5）の記録．起動し直しても，問い合わせで反映済みの利用をきっかけに
/// もう一度問い合わせないよう，データの置き場所に `probe.json` として保存し，起動時に読み戻す．
/// 保存するのは時刻と使用率などの数値だけ．
///
/// 形式（使用率とリセット時刻は `latest.json` の `rate_limits` と同じ形．枠が増えたら `rate_limits` に足す）:
/// 各枠の `observed_at` は，その枠の値を実際に問い合わせで得た時刻（応答に無く維持しただけの枠には付け直さない）．
/// ```json
/// {"started_at": 1797150000, "succeeded_at": 1797150005,
///  "rate_limits": {"five_hour": {"used_percentage": 23.5, "resets_at": 1797160000, "observed_at": 1797150005},
///                  "seven_day": {"used_percentage": 41.2, "resets_at": 1797600000, "observed_at": 1797140000}}}
/// ```
/// `observed_at` の無い前の形式は，`succeeded_at` を各枠の時刻として読む．
public struct ProbeRecord: Equatable, Sendable {
    /// 前回の問い合わせを始めた時刻（成功・失敗を問わない）
    public var startedAt: Double?
    /// 前回の問い合わせが成功した（値を読み取れた）時刻
    public var succeededAt: Double?
    /// 問い合わせで得た値（`updatedAt` は使わない）
    public var values: Snapshot
    /// 枠ごとの，その値を実際に得た時刻．キーは `rate_limits` の枠の名前（`five_hour` など）
    public var observedAt: [String: Double]

    public static let fileName = "probe.json"
    static let fiveHourKey = "five_hour"
    static let sevenDayKey = "seven_day"

    public init(
        startedAt: Double? = nil, succeededAt: Double? = nil, values: Snapshot = Snapshot(),
        observedAt: [String: Double] = [:]
    ) {
        self.startedAt = startedAt
        self.succeededAt = succeededAt
        self.values = values
        self.observedAt = observedAt
    }

    /// 5時間枠の値を得た時刻．枠ごとの時刻が無ければ成功時刻．値が無ければ nil．
    public var fiveHourObservedAt: Double? { observed(Self.fiveHourKey, values.fiveHour) }
    /// 週枠の値を得た時刻．枠ごとの時刻が無ければ成功時刻．値が無ければ nil．
    public var sevenDayObservedAt: Double? { observed(Self.sevenDayKey, values.sevenDay) }

    private func observed(_ key: String, _ window: RateWindow?) -> Double? {
        guard window != nil else { return nil }
        return observedAt[key] ?? succeededAt
    }

    /// 問い合わせで得た値を記録に取り込む．得た枠は，その問い合わせの値と時刻で置き換える（採用規則は使わない．
    /// アカウントの切り替えなどでリセット時刻が前になった値も，次の起動で使えるようにするため）．
    /// 得なかった枠は，値も得た時刻も維持する．
    public mutating func applyProbe(_ snapshot: Snapshot, at time: Double) {
        // 前の形式から読んだ枠は，ここで成功時刻を枠ごとの時刻として残す（成功時刻を付け直す前に）
        for (key, window) in [(Self.fiveHourKey, values.fiveHour), (Self.sevenDayKey, values.sevenDay)]
        where window != nil && observedAt[key] == nil {
            observedAt[key] = succeededAt
        }
        if let w = snapshot.fiveHour { values.fiveHour = w; observedAt[Self.fiveHourKey] = time }
        if let w = snapshot.sevenDay { values.sevenDay = w; observedAt[Self.sevenDayKey] = time }
        succeededAt = time
    }

    /// 時計のずれとみなす許容（秒）．これより先の時刻は未来の時刻として扱う．
    public static let futureTolerance: Double = 60

    /// 起動時に読み戻した記録を整える．
    /// - 開始時刻が未来なら，いまの時刻にする（問い合わせが時計の追いつくまで止まらないように）．
    /// - 成功時刻が未来なら，成功時刻も値も使わない（未来の成功時刻は手元の値の最終更新を未来にして問い合わせを止め，
    ///   その時に得た値は未来のリセット時刻を持ちうるため，採用規則で正しい値を無視させてしまう）．
    public func restored(now: Double) -> ProbeRecord {
        var record = self
        if let started = record.startedAt, started > now + Self.futureTolerance { record.startedAt = now }
        if let succeeded = record.succeededAt, succeeded > now + Self.futureTolerance {
            record.succeededAt = nil
            record.values = Snapshot()
            record.observedAt = [:]
        }
        // 枠ごとの時刻が未来の枠も使わない
        if let t = record.observedAt[Self.fiveHourKey], t > now + Self.futureTolerance {
            record.values.fiveHour = nil
            record.observedAt[Self.fiveHourKey] = nil
        }
        if let t = record.observedAt[Self.sevenDayKey], t > now + Self.futureTolerance {
            record.values.sevenDay = nil
            record.observedAt[Self.sevenDayKey] = nil
        }
        return record
    }

    // MARK: 読み書き

    /// JSON を読み取る．JSON として読めない場合は nil．項目が欠けている，型が合わない値は無しとして扱う．
    public static func parse(_ data: Data) -> ProbeRecord? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var values = Snapshot.parse(data)
        else { return nil }
        values.updatedAt = nil
        let limits = root["rate_limits"] as? [String: Any]
        var observedAt: [String: Double] = [:]
        for (key, window) in [(fiveHourKey, values.fiveHour), (sevenDayKey, values.sevenDay)] where window != nil {
            if let t = Snapshot.number((limits?[key] as? [String: Any])?["observed_at"]) { observedAt[key] = t }
        }
        return ProbeRecord(
            startedAt: Snapshot.number(root["started_at"]),
            succeededAt: Snapshot.number(root["succeeded_at"]),
            values: values, observedAt: observedAt)
    }

    /// ファイルから読み取る．ファイルが無い，空，壊れている場合は nil．
    public static func load(from url: URL) -> ProbeRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    /// JSON に書き出す．値の無い項目は書かない．
    public func encoded() -> Data {
        var root: [String: Any] = [:]
        if let startedAt { root["started_at"] = startedAt }
        if let succeededAt { root["succeeded_at"] = succeededAt }
        var limits: [String: Any] = [:]
        if let w = values.fiveHour { limits[Self.fiveHourKey] = Self.window(w, observedAt: fiveHourObservedAt) }
        if let w = values.sevenDay { limits[Self.sevenDayKey] = Self.window(w, observedAt: sevenDayObservedAt) }
        if !limits.isEmpty { root["rate_limits"] = limits }
        // 辞書は数値と文字列だけなので失敗しない
        return (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// 同じディレクトリの一時ファイルに書いてから置き換える（`latest.json` と同じく，読み手が書きかけを読まない）．
    public func save(to url: URL) throws {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try encoded().write(to: temporary)
        if rename(temporary.path, url.path) != 0 {
            let code = errno
            try? manager.removeItem(at: temporary)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private static func window(_ w: RateWindow, observedAt: Double?) -> [String: Any] {
        var dict: [String: Any] = ["used_percentage": w.usedPercentage, "resets_at": w.resetsAt]
        if let observedAt { dict["observed_at"] = observedAt }
        return dict
    }
}
