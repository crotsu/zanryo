import Foundation
import ZanryoCore

/// 問い合わせ（仕様書 6.5）のために claude コマンドを1回実行する．
/// アプリ自身は通信せず，認証情報も読まない．起動した claude コマンドがそれらを行う．
enum ProbeRunner {
    /// コマンドを実行し，標準出力を返す．起動できない，0以外で終わった，時間切れのいずれでも nil．
    /// 終わるまで戻らないため，メインスレッドの外で呼ぶ．
    static func run(executable: String) -> Data? {
        let fileManager = FileManager.default
        // 標準出力は一時ファイルで受ける（パイプと違い，読み手が詰まって止まることがない）
        let outputURL = fileManager.temporaryDirectory
            .appendingPathComponent("zanryo-probe-\(UUID().uuidString).out")
        guard fileManager.createFile(atPath: outputURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL)
        else { return nil }
        defer {
            try? output.close()
            try? fileManager.removeItem(at: outputURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Probe.arguments
        // 作業ディレクトリの設定や CLAUDE.md を拾わないよう，一時ディレクトリで動かす
        process.currentDirectoryURL = fileManager.temporaryDirectory
        process.standardInput = FileHandle.nullDevice  // 標準入力は閉じる
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return nil }

        if finished.wait(timeout: .now() + Probe.timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
            return nil
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return try? Data(contentsOf: outputURL)
    }
}
