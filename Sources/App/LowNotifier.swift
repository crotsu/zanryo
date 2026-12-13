import Foundation
import UserNotifications
import ZanryoCore

/// 残量が少ないときの通知を送る．通知すべきかの判定は Core（LowNotice）が行い，
/// ここでは設定と通知済みの記録（UserDefaults），許可，送信だけを扱う．
@MainActor
final class LowNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let enabledKey = "notifyWhenLow"
    private static func notifiedKey(_ kind: WindowKind) -> String { "notifiedResetsAt.\(kind.rawValue)" }

    private let defaults = UserDefaults.standard
    /// 通知の送り先．nil のときは許可を求めず，送信もしない．
    private let center: UNUserNotificationCenter?
    /// 送信の結果を待っている枠（同じ通知を重ねて送らないため）
    private var sending: Set<WindowKind> = []

    override init() {
        // 環境変数 ZANRYO_DISABLE_NOTIFICATIONS=1 で送信を止められる（検証用）．
        // .app の外で直接実行した場合は通知センターを使えないため，同じく止める．
        let disabled = ProcessInfo.processInfo.environment["ZANRYO_DISABLE_NOTIFICATIONS"] == "1"
        center = disabled || Bundle.main.bundleIdentifier == nil ? nil : .current()
        super.init()
        center?.delegate = self
    }

    /// 「残量が少ないときに通知」の切り替え．既定はオン．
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
    func check(state: UsageState, now: Double) {
        guard let center else { return }
        var notified: [WindowKind: Double] = [:]
        for kind in WindowKind.allCases {
            notified[kind] = defaults.object(forKey: Self.notifiedKey(kind)) as? Double
        }
        let pending = LowNotice.pending(state: state, now: now, enabled: isEnabled, notified: notified)
        for notice in pending where !sending.contains(notice.kind) {
            sending.insert(notice.kind)
            Task {
                defer { sending.remove(notice.kind) }
                let status = await center.notificationSettings().authorizationStatus
                guard status == .authorized || status == .provisional else { return }
                let content = UNMutableNotificationContent()
                content.title = notice.title
                content.body = notice.body
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: "low.\(notice.kind.rawValue)", content: content, trigger: nil)
                guard (try? await center.add(request)) != nil else { return }
                // 送れたときだけ通知済みとして記録する
                defaults.set(notice.resetsAt, forKey: Self.notifiedKey(notice.kind))
            }
        }
    }

    /// アプリが前面にあるとき（メニューを開いている間など）でも通知を表示する．
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
