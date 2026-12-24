import Foundation

/// 問い合わせ（仕様書 6.5）の記録．起動し直しても，問い合わせで反映済みの利用をきっかけに
/// もう一度問い合わせないよう，データの置き場所に `probe.json` として保存し，起動時に読み戻す．
/// 保存するのは時刻と使用率などの数値だけ．
///
/// 形式（使用率とリセット時刻は `latest.json` の `rate_limits` と同じ形．枠が増えたら `rate_limits` に足す）:
/// ```json
/// {"started_at": 1797150000, "succeeded_at": 1797150005,
///  "rate_limits": {"five_hour": {"used_percentage": 23.5, "resets_at": 1797160000},
///                  "seven_day": {"used_percentage": 41.2, "resets_at": 1797600000}}}
/// ```
public struct ProbeRecord: Equatable, Sendable {
    /// 前回の問い合わせを始めた時刻（成功・失敗を問わない）
    public var startedAt: Double?
    /// 前回の問い合わせが成功した（値を読み取れた）時刻
    public var succeededAt: Double?
    /// 問い合わせで得た値（`updatedAt` は使わない）
    public var values: Snapshot

    public static let fileName = "probe.json"

    public init(startedAt: Double? = nil, succeededAt: Double? = nil, values: Snapshot = Snapshot()) {
        self.startedAt = startedAt
        self.succeededAt = succeededAt
        self.values = values
    }

    /// 問い合わせで得た値を，採用規則（仕様書 6.1）で記録に取り込む．
    public mutating func applyProbe(_ snapshot: Snapshot, at time: Double) {
        values.fiveHour = UsageState.adopt(held: values.fiveHour, new: snapshot.fiveHour)
        values.sevenDay = UsageState.adopt(held: values.sevenDay, new: snapshot.sevenDay)
        succeededAt = max(succeededAt ?? time, time)
    }

    // MARK: 読み書き

    /// JSON を読み取る．JSON として読めない場合は nil．項目が欠けている，型が合わない値は無しとして扱う．
    public static func parse(_ data: Data) -> ProbeRecord? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var values = Snapshot.parse(data)
        else { return nil }
        values.updatedAt = nil
        return ProbeRecord(
            startedAt: Snapshot.number(root["started_at"]),
            succeededAt: Snapshot.number(root["succeeded_at"]),
            values: values)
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
        if let w = values.fiveHour { limits["five_hour"] = Self.window(w) }
        if let w = values.sevenDay { limits["seven_day"] = Self.window(w) }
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

    private static func window(_ w: RateWindow) -> [String: Any] {
        ["used_percentage": w.usedPercentage, "resets_at": w.resetsAt]
    }
}
