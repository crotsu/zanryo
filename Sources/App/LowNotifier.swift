import Foundation
import UserNotifications
import ZanryoCore

/// 使用率が高いときの通知を送る．通知すべきかの判定は Core（LowNotice）が行い，
/// ここでは設定と通知済みの記録（UserDefaults），許可，送信だけを扱う．
@MainActor
final class LowNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let enabledKey = "notifyWhenLow"
    private static func notifiedKey(_ kind: WindowKind) -> String { "notifiedResetsAt.\(kind.rawValue)" }
    /// Codex の枠の通知済みの記録．Claude Code の枠とは別のキーにする
    private static func codexNotifiedKey(_ kind: CodexWindowKind) -> String { "codexNotifiedResetsAt.\(kind.key)" }
    /// Antigravity の週の枠の通知済みの記録．グループの名前ごとに別のキーにする
    private static func antigravityNotifiedKey(_ key: String) -> String { "antigravityNotifiedResetsAt.\(key)" }

    private let defaults = UserDefaults.standard
    /// 通知の送り先．nil のときは許可を求めず，送信もしない．
    private let center: UNUserNotificationCenter?
    /// 送信の結果を待っている通知の識別子（同じ通知を重ねて送らないため）
    private var sending: Set<String> = []

    override init() {
        // 環境変数 ZANRYO_DISABLE_NOTIFICATIONS=1 で送信を止められる（検証用）．
        // .app の外で直接実行した場合は通知センターを使えないため，同じく止める．
        let disabled = ProcessInfo.processInfo.environment["ZANRYO_DISABLE_NOTIFICATIONS"] == "1"
        center = disabled || Bundle.main.bundleIdentifier == nil ? nil : .current()
        super.init()
        center?.delegate = self
    }

    /// 「使用率が高いときに通知」の切り替え．既定はオン．
    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// 通知の許可を求める（未決定のときだけ macOS が確認を出す）．結果が出たら completion を呼ぶ．
    func requestAuthorization(completion: @escaping @MainActor () -> Void) {
        guard let center else { return }
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            completion()
        }
    }

    /// 出すべき通知があれば送る．許可されていない場合は何もしない．
    func check(state: UsageState, codex: CodexState?, antigravity: AntigravityState?, now: Double) {
        guard center != nil else { return }
        var notified: [WindowKind: Double] = [:]
        for kind in WindowKind.allCases {
            notified[kind] = defaults.object(forKey: Self.notifiedKey(kind)) as? Double
        }
        for notice in LowNotice.pending(state: state, now: now, enabled: isEnabled, notified: notified) {
            send(
                identifier: "low.\(notice.kind.rawValue)", title: notice.title, body: notice.body,
                resetsAt: notice.resetsAt, notifiedKey: Self.notifiedKey(notice.kind))
        }

        var codexNotified: [CodexWindowKind: Double] = [:]
        for kind in Set((codex?.windows ?? []).map(\.kind)) {
            codexNotified[kind] = defaults.object(forKey: Self.codexNotifiedKey(kind)) as? Double
        }
        let codexPending = Codex.pendingNotices(
            state: codex, now: now, enabled: isEnabled, notified: codexNotified)
        for notice in codexPending {
            send(
                identifier: "low.codex.\(notice.kind.key)", title: notice.title, body: notice.body,
                resetsAt: notice.resetsAt, notifiedKey: Self.codexNotifiedKey(notice.kind))
        }

        var antigravityNotified: [String: Double] = [:]
        for key in Set((antigravity?.windows ?? []).map { $0.groupName ?? "" }) {
            antigravityNotified[key] = defaults.object(forKey: Self.antigravityNotifiedKey(key)) as? Double
        }
        let antigravityPending = Antigravity.pendingNotices(
            state: antigravity, now: now, enabled: isEnabled, notified: antigravityNotified)
        for notice in antigravityPending {
            send(
                identifier: "low.antigravity.\(notice.key)", title: notice.title, body: notice.body,
                resetsAt: notice.resetsAt, notifiedKey: Self.antigravityNotifiedKey(notice.key))
        }
    }

    /// 通知を1件送り，送れたときだけ通知済みとして記録する．
    private func send(identifier: String, title: String, body: String, resetsAt: Double, notifiedKey: String) {
        guard let center, !sending.contains(identifier) else { return }
        sending.insert(identifier)
        Task {
            defer { sending.remove(identifier) }
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            guard (try? await center.add(request)) != nil else { return }
            defaults.set(resetsAt, forKey: notifiedKey)
        }
    }

    /// アプリが前面にあるとき（メニューを開いている間など）でも通知を表示する．
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
