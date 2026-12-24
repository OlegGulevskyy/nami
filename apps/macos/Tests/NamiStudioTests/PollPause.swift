import Foundation

func pollPause() async throws {
    await withCheckedContinuation { continuation in
        let uncoalesced = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
        uncoalesced.schedule(deadline: .now() + .milliseconds(5), leeway: .nanoseconds(0))
        uncoalesced.setEventHandler {
            uncoalesced.cancel()
            continuation.resume()
        }
        uncoalesced.resume()
    }
    try Task.checkCancellation()
}
