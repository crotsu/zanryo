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

/// latest.json を1回読んだ結果．
public struct Snapshot: Equatable, Sendable {
    public var updatedAt: Double?
    public var fiveHour: RateWindow?
    public var sevenDay: RateWindow?
    /// モデル専用の枠（問い合わせ由来だけ．latest.json には無い）．
    /// nil は応答に情報が無かったこと，空の配列は契約にモデル専用の枠が無いことを表す
    public var modelScopes: [ModelScope]?

    public init(
        updatedAt: Double? = nil, fiveHour: RateWindow? = nil, sevenDay: RateWindow? = nil,
        modelScopes: [ModelScope]? = nil
    ) {
        self.updatedAt = updatedAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.modelScopes = modelScopes
    }

    /// JSONを読み取る．JSONとして読めない場合は nil を返す．
    /// 項目が欠けている枠や，型が合わない枠は nil にする．
    public static func parse(_ data: Data) -> Snapshot? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let limits = root["rate_limits"] as? [String: Any]
        return Snapshot(
            updatedAt: number(root["updated_at"]),
            fiveHour: window(limits?["five_hour"]),
            sevenDay: window(limits?["seven_day"])
        )
    }

    /// ファイルから読み取る．ファイルが無い，空，壊れている場合は nil を返す．
    public static func load(from url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    private static func window(_ value: Any?) -> RateWindow? {
        guard let dict = value as? [String: Any],
              let used = number(dict["used_percentage"]),
              let resets = number(dict["resets_at"])
        else { return nil }
        return RateWindow(usedPercentage: used, resetsAt: resets)
    }

    static func number(_ value: Any?) -> Double? {
        // 真偽値は NSNumber として数値に変換できてしまうため除く．
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
}
