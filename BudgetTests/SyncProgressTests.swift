import XCTest
@testable import Budget

@MainActor
final class SyncProgressTests: XCTestCase {
    private let banks = [(id: "a", name: "First Bank"), (id: "b", name: "Second Bank")]

    private func state(_ id: String, in progress: SyncProgress) -> SyncProgress.Step.State? {
        progress.steps.first { $0.id == id }?.state
    }

    func testStepsOfASync() {
        let progress = SyncProgress()
        progress.start(banks: banks, checksFixedCosts: false)
        XCTAssertEqual(progress.steps.map(\.id), [SyncProgress.prepareID, "a", "b", SyncProgress.sortID, SyncProgress.balanceID])
        XCTAssertEqual(progress.current?.id, SyncProgress.prepareID)
        XCTAssertTrue(progress.showsButton, "by itself: only the small button")
        XCTAssertFalse(progress.isCovering)
        XCTAssertEqual(progress.fraction, 0.1, accuracy: 0.001)

        progress.complete(SyncProgress.prepareID)
        progress.follow(.account(bankID: "a", name: "Savings", index: 2, count: 2))
        XCTAssertEqual(progress.title, "First Bank")
        XCTAssertEqual(progress.subtitle, "Savings (2 of 2)")
        progress.follow(.bank(bankID: "a", payments: 12, error: nil))
        XCTAssertEqual(state("a", in: progress), .done)
        progress.follow(.bank(bankID: "b", payments: 0, error: nil))
        progress.complete(SyncProgress.sortID)
        progress.complete(SyncProgress.balanceID)
        // Not in this sync: nothing happens.
        progress.begin(SyncProgress.fixedCostsID)
        progress.finish(added: 3)
        XCTAssertFalse(progress.isRunning)
        XCTAssertFalse(progress.hasProblem)
        XCTAssertEqual(progress.title, "3 new payments to check")
        XCTAssertEqual(progress.fraction, 1)
    }

    func testCoverTakesOverARunningSync() {
        let progress = SyncProgress()
        progress.start(banks: banks, checksFixedCosts: true)
        progress.complete(SyncProgress.prepareID)
        progress.cover()
        XCTAssertTrue(progress.isCovering)
        XCTAssertFalse(progress.showsButton)
        XCTAssertEqual(state(SyncProgress.prepareID, in: progress), .done, "the running sync goes on")

        // Continue in the background: the small button is back.
        progress.uncover()
        XCTAssertFalse(progress.isCovering)
        XCTAssertTrue(progress.showsButton)

        // A new pull-down after it finished starts with a clean list.
        progress.finish(added: 0)
        progress.cover()
        XCTAssertTrue(progress.steps.isEmpty)
        progress.start(banks: banks, checksFixedCosts: false)
        XCTAssertFalse(progress.showsButton)
    }

    func testProblemsAreShownWhereTheyHappened() {
        let progress = SyncProgress()
        progress.cover()
        progress.start(banks: banks, checksFixedCosts: false)
        progress.complete(SyncProgress.prepareID)
        progress.follow(.bank(bankID: "a", payments: 0, error: BankError.http(429, "")))
        progress.follow(.bank(bankID: "b", payments: 0, error: URLError(.notConnectedToInternet)))
        progress.stop(BankError.http(429, ""))
        XCTAssertEqual(state("a", in: progress), .failed)
        XCTAssertEqual(state("b", in: progress), .failed)
        XCTAssertEqual(state(SyncProgress.sortID, in: progress), .waiting)
        XCTAssertEqual(progress.title, "Not everything was synced")
        XCTAssertTrue(progress.isCovering, "stays until you close it")
        progress.uncover()
        XCTAssertFalse(progress.showsButton)

        // Stopped before any bank was asked.
        progress.start(banks: banks, checksFixedCosts: false)
        progress.complete(SyncProgress.prepareID)
        progress.stop(BankError.missingKey)
        XCTAssertEqual(state("a", in: progress), .failed)
        XCTAssertEqual(state("b", in: progress), .waiting)
    }

    func testErrorsInWordsYouCanUse() {
        XCTAssertEqual(SyncProgress.explain(URLError(.notConnectedToInternet)), "No internet connection.")
        XCTAssertTrue(SyncProgress.explain(BankError.http(429, "{}")).contains("Try again later"))
        XCTAssertTrue(SyncProgress.explain(BankError.http(401, "{}")).contains("connect it again"))
    }
}
