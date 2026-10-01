import Foundation

/// Run an async operation to completion from a synchronous command.
///
/// meetfacts's root command is deliberately a synchronous `ParsableCommand`, and
/// this helper is the price of that. It is not an oversight — it is load
/// bearing.
///
/// The daemon ends in `NSApplication.run()`, which must own the main thread
/// outright. Entered from inside a Swift concurrency Task instead, the main
/// *dispatch queue* is never drained: run-loop sources still fire, so the
/// timers still fire, but every `DispatchQueue.main.async` is silently dropped
/// — which kills the SIGINT source (^C stops working) and any main-queue hop
/// the recorder or transcription coordinator makes. Measured, not assumed:
/// under a synchronous entry a `main.async` block runs; under an async one it
/// does not, while run-loop timers fire in both.
///
/// So: keep the root synchronous, and block here for the handful of
/// subcommands that need to await something.
func runBlocking<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) throws -> T {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var outcome: Result<T, Error>?
    Task.detached {
        do {
            outcome = .success(try await operation())
        } catch {
            outcome = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()
    return try outcome!.get()
}
