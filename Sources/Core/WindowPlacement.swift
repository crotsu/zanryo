import CoreGraphics
import Foundation

/// 常時表示ウィンドウの位置の計算（UIに依存しない）．
/// 座標は AppKit と同じく左下が原点．
public enum WindowPlacement {
    /// 初期位置で画面の端から空ける幅
    public static let margin: CGFloat = 12
    /// これ以上動いたらドラッグとみなす距離
    public static let dragThreshold: CGFloat = 4

    /// 初期位置．メイン画面の右上（メニューバーのすぐ下，端から少し内側）．
    /// - Parameter visibleFrame: メイン画面のうち，メニューバーと Dock を除いた範囲
    public static func defaultOrigin(windowSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        CGPoint(
            x: visibleFrame.maxX - windowSize.width - margin,
            y: visibleFrame.maxY - windowSize.height - margin
        )
    }

    /// ウィンドウ全体が，いずれかの画面の中に収まっているか．
    public static func isOnScreen(_ frame: CGRect, screenFrames: [CGRect]) -> Bool {
        screenFrames.contains { $0.contains(frame) }
    }

    /// 起動時などに使う位置．保存した位置が無いか，現在の画面の外になる場合は初期位置を返す．
    public static func resolveOrigin(
        saved: CGPoint?, windowSize: CGSize, screenFrames: [CGRect], mainVisibleFrame: CGRect
    ) -> CGPoint {
        if let saved, isOnScreen(CGRect(origin: saved, size: windowSize), screenFrames: screenFrames) {
            return saved
        }
        return defaultOrigin(windowSize: windowSize, visibleFrame: mainVisibleFrame)
    }

    /// 押してからの移動量がドラッグにあたるか（あたらなければクリック）．
    public static func isDrag(dx: CGFloat, dy: CGFloat) -> Bool {
        (dx * dx + dy * dy).squareRoot() >= dragThreshold
    }
}
