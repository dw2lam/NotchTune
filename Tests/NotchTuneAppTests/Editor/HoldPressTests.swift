import Foundation
import Testing
@testable import NotchTuneApp

/// The press the tabs, the Vitals widgets and the cards share.
@MainActor
struct HoldPressTests {
    private final class Count { var holds = 0 }

    private func wait() async throws { try await Task.sleep(for: .seconds(HoldToEdit.duration + 0.15)) }

    @Test
    func heldStillItEditsAndIsNoClick() async throws {
        let press = HoldPress<Int>(), count = Count()
        press.change(1, by: .zero) { count.holds += 1 }
        press.change(1, by: CGSize(width: 2, height: 2)) { count.holds += 1 }
        try await wait()
        #expect(count.holds == 1)
        // The same press goes on to move what it's on.
        press.change(1, by: CGSize(width: 9, height: 0), onHold: nil)
        #expect(press.hasMoved)
        let ended = try #require(press.end())
        #expect(ended.id == 1 && ended.wasHeld && ended.hasMoved)
        #expect(press.end() == nil && !press.hasMoved)
    }

    @Test
    func movedLetGoOrCancelledItNeverEdits() async throws {
        let count = Count()
        let moved = HoldPress<Int>(), released = HoldPress<Int>(), cancelled = HoldPress<Int>(), idle = HoldPress<Int>()
        for press in [moved, released, cancelled] { press.change(1, by: .zero) { count.holds += 1 } }
        idle.change(1, by: .zero, onHold: nil)
        moved.change(1, by: CGSize(width: 0, height: 6)) { count.holds += 1 }
        let click = try #require(released.end())
        #expect(!click.wasHeld && !click.hasMoved)
        cancelled.cancel()
        try await wait()
        #expect(count.holds == 0)
        #expect(moved.end()?.wasHeld == false && idle.end()?.wasHeld == false)
    }

    @Test
    func aPressOnAnotherStartsOver() async throws {
        let press = HoldPress<Int>(), count = Count()
        press.change(1, by: CGSize(width: 9, height: 0)) { count.holds += 1 }
        press.change(2, by: .zero) { count.holds += 10 }
        #expect(!press.hasMoved)
        try await wait()
        #expect(count.holds == 10 && press.end()?.id == 2)
    }
}

@MainActor
struct StepQueueTests {
    private final class Log { var taken: [Int] = [] }

    @Test
    func pressesDuringAnAnswerAddUp() async throws {
        let queue = StepQueue(), log = Log()
        let answer: () async -> Bool = {
            await Task.yield()
            log.taken.append(queue.take())
            return true
        }
        queue.add(1, isFine: false, answer: answer)
        queue.add(1, isFine: false, answer: answer)
        queue.add(-1, isFine: true, answer: answer)
        while log.taken.isEmpty { await Task.yield() }
        #expect(log.taken == [7])
        queue.add(-1, isFine: false, answer: answer)
        while log.taken.count < 2 { await Task.yield() }
        #expect(log.taken == [7, -4])
    }

    @Test
    func withNothingToMoveItLetsGo() async throws {
        let queue = StepQueue(), log = Log()
        queue.add(1, isFine: false) { log.taken.append(0); return false }
        while log.taken.isEmpty { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        #expect(log.taken == [0] && queue.take() == 0)
    }
}
