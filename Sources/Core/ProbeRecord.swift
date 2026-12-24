import Foundation

/// 問い合わせ（仕様書 6.5）の記録．起動し直しても，問い合わせで反映済みの利用をきっかけに
/// もう一度問い合わせないよう，データの置き場所に `probe.json` として保存し，起動時に読み戻す．
/// 保存するのは時刻と使用率などの数値と，上限に達しているかの真偽値だけ（枠のIDなど，応答から写した識別子は保存しない）．
///
/// 形式（使用率とリセット時刻は `latest.json` の `rate_limits` と同じ形．枠が増えたら `rate_limits` に足す）:
/// 各枠の `observed_at` は，その枠の値を実際に問い合わせで得た時刻（応答に無く維持しただけの枠には付け直さない）．
/// ```json
/// {"started_at": 1797150000, "succeeded_at": 1797150005,
///  "rate_limits": {"five_hour": {"used_percentage": 23.5, "resets_at": 1797160000, "observed_at": 1797150005},
///                  "seven_day": {"used_percentage": 41.2, "resets_at": 1797600000, "observed_at": 1797140000}}}
/// ```
/// `observed_at` の無い前の形式は，`succeeded_at` を各枠の時刻として読む．
///
/// モデル専用の枠（仕様書 6.7）は `model_scopes` に置く．`observed_at` はその一覧を問い合わせで得た時刻，
/// `scopes` は枠ごとの使用率，リセット時刻，上限に達しているか．枠のIDは保存しない（応答から写した識別子を
/// 手元に残さないため）．`scopes` が空の配列なら，契約にモデル専用の枠が無いことを表す．
/// ```json
/// "model_scopes": {"observed_at": 1797150005,
///                  "scopes": [{"used_percentage": 100, "resets_at": 1797458400, "at_limit": true}]}
/// ```
/// `model_scopes` の無い記録（前の形式を含む）は，モデル専用の枠の値が無いものとして読む．
public struct ProbeRecord: Equatable, Sendable {
    /// 前回の問い合わせを始めた時刻（成功・失敗を問わない）
    public var startedAt: Double?
    /// 前回の問い合わせが成功した（値を読み取れた）時刻
    public var succeededAt: Double?
    /// 問い合わせで得た値（`updatedAt` は使わない）
    public var values: Snapshot
    /// 枠ごとの，その値を実際に得た時刻．キーは `rate_limits` の枠の名前（`five_hour` など）
    public var observedAt: [String: Double]
    /// 問い合わせで得たモデル専用の枠（仕様書 6.7）．得たことが無ければ nil，枠が無い契約なら空の配列．
    /// 読み戻した枠のIDは保存していないため，`restoredID` で付け直したものになる
    public var modelScopes: [ModelScope]?
    /// `modelScopes` を問い合わせで得た時刻
    public var modelScopesObservedAt: Double?

    public static let fileName = "probe.json"
    static let fiveHourKey = "five_hour"
    static let sevenDayKey = "seven_day"
    static let modelScopesKey = "model_scopes"

    /// 読み戻したモデル専用の枠に付けるID（"#1"，"#2"…）．応答の枠のIDとは別の形にして，
    /// 起動後の問い合わせでは同じIDの枠として扱わない（その応答の値をそのまま採用する）
    public static func restoredID(_ index: Int) -> String { "#\(index + 1)" }

    public init(
        startedAt: Double? = nil, succeededAt: Double? = nil, values: Snapshot = Snapshot(),
        observedAt: [String: Double] = [:], modelScopes: [ModelScope]? = nil, modelScopesObservedAt: Double? = nil
    ) {
        self.startedAt = startedAt
        self.succeededAt = succeededAt
        self.values = values
        self.observedAt = observedAt
        self.modelScopes = modelScopes
        self.modelScopesObservedAt = modelScopesObservedAt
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
        // モデル専用の枠も，応答にあればその値と時刻で置き換え，無ければ（nil）維持する．空の配列は空として残す
        if let scopes = snapshot.modelScopes { modelScopes = scopes; modelScopesObservedAt = time }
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
            record.modelScopes = nil
            record.modelScopesObservedAt = nil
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
        if let t = record.modelScopesObservedAt, t > now + Self.futureTolerance {
            record.modelScopes = nil
            record.modelScopesObservedAt = nil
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
        let succeededAt = Snapshot.number(root["succeeded_at"])
        let scopes = modelScopes(root[modelScopesKey])
        return ProbeRecord(
            startedAt: Snapshot.number(root["started_at"]),
            succeededAt: succeededAt,
            values: values, observedAt: observedAt,
            modelScopes: scopes?.scopes,
            modelScopesObservedAt: scopes.flatMap { $0.observedAt ?? succeededAt })
    }

    /// `model_scopes` を読む．無い，型が合わない，枠のどれかが壊れている場合は nil（値が無いものとして扱う）．
    private static func modelScopes(_ value: Any?) -> (scopes: [ModelScope], observedAt: Double?)? {
        guard let dict = value as? [String: Any], let list = dict["scopes"] as? [Any] else { return nil }
        var scopes: [ModelScope] = []
        for (index, item) in list.enumerated() {
            guard let entry = item as? [String: Any],
                  let used = Snapshot.number(entry["used_percentage"]),
                  let resets = Snapshot.number(entry["resets_at"])
            else { return nil }
            let atLimit: Bool
            switch entry["at_limit"] {
            case nil, is NSNull:
                atLimit = false
            case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID():
                atLimit = n.boolValue
            default:
                return nil
            }
            scopes.append(ModelScope(id: restoredID(index), usedPercentage: used, resetsAt: resets, atLimit: atLimit))
        }
        return (scopes, Snapshot.number(dict["observed_at"]))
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
        if let modelScopes {
            // 枠のIDは書かない
            var dict: [String: Any] = [
                "scopes": modelScopes.map {
                    ["used_percentage": $0.window.usedPercentage, "resets_at": $0.window.resetsAt, "at_limit": $0.atLimit]
                        as [String: Any]
                },
            ]
            if let modelScopesObservedAt { dict["observed_at"] = modelScopesObservedAt }
            root[Self.modelScopesKey] = dict
        }
        // 辞書は数値，真偽値，配列と辞書だけなので失敗しない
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
