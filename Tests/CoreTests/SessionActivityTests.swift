import Foundation
import Testing
@testable import ZanryoCore

@Suite struct SessionActivityTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zanryo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL, modified: Double) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(manager.createFile(atPath: url.path, contents: nil))
        try manager.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
    }

    @Test func 下の階層も含めてjsonlの最も新しい更新時刻を返す() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("a/one.jsonl"), modified: 1000)
        try touch(root.appendingPathComponent("b/two.jsonl"), modified: 3000)
        try touch(root.appendingPathComponent("b/session/subagents/three.jsonl"), modified: 5000)
        try touch(root.appendingPathComponent("top.jsonl"), modified: 2000)
        // jsonl 以外と，jsonl という名前のディレクトリは見ない
        try touch(root.appendingPathComponent("b/newer.json"), modified: 9000)
        try touch(root.appendingPathComponent("b/notes.txt"), modified: 9000)
        try touch(root.appendingPathComponent("dir.jsonl/inner.txt"), modified: 9000)
        #expect(Codex.latestSessionActivity(in: root) == 5000)
    }

    @Test func 空のディレクトリや存在しないディレクトリでは無しになる() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Codex.latestSessionActivity(in: root) == nil)
        try touch(root.appendingPathComponent("a/notes.txt"), modified: 1000)
        #expect(Codex.latestSessionActivity(in: root) == nil)
        #expect(Codex.latestSessionActivity(in: root.appendingPathComponent("missing")) == nil)
    }
}
