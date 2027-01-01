import Foundation
import Testing
@testable import Shrinkage

struct SubprocessTests {
    private let sleep = Subprocess(executableURL: URL(fileURLWithPath: "/bin/sleep"))

    /// Stopping a run must read as a cancellation, not as the tool failing
    /// with the signal that ended it.
    @Test func cancellingTerminatesAndThrowsCancellation() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { try await sleep.run(arguments: ["30"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(10))
    }
}
