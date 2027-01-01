import Foundation
import Testing
@testable import Shrinkage

struct FFmpegArgumentsTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageFFmpegArgs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Clearing the way for the result must never remove the original.
    @Test func neverWritesOverTheOriginal() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "clip.mp4")
        try Data(repeating: 1, count: 16).write(to: file)
        let tool = Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        let ffmpeg = FFmpeg(ffmpeg: tool, ffprobe: tool)
        await #expect(throws: FFmpegError.wouldReplaceOriginal) {
            try await ffmpeg.convert(arguments: [], source: file, destination: file, duration: 1) { _ in }
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
