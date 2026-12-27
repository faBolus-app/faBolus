import Foundation
import os
import Testing

@testable import faBolusCore

/// One test: what it is about is the process's own.
@Suite struct AppErrorsTests {
    private struct Refused: LocalizedError {
        var errorDescription: String? { "the account someone@example.com was refused" }
    }

    @Test func errorsAreHeldForTheAppAndCarryNoWordsOfTheirOwn() {
        let told = OSAllocatedUnfairLock<[String]>(initialState: [])
        AppErrors.note("before the app", CocoaError(.fileWriteOutOfSpace))
        AppErrors.deliver { entry in told.withLock { $0.append(entry.text) } }
        AppErrors.note("after", Refused())
        AppErrors.note("with no error")
        AppErrors.deliver(to: nil)
        let texts = told.withLock { $0 }
        #expect(texts.first == "before the app: NSCocoaErrorDomain 640")
        #expect(texts.contains { $0.hasPrefix("after: ") } && texts.last == "with no error")
        #expect(!texts.contains { $0.contains("example.com") })

        let under = NSError(
            domain: "Outer", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: "Inner", code: 2)])
        #expect(AppErrors.code(of: under) == "Outer 1, Inner 2")
    }
}
