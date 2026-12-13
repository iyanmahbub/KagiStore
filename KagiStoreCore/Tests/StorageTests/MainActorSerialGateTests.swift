// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

@MainActor
final class MainActorSerialGateTests: XCTestCase {
    @MainActor
    private final class Counters {
        var holders = 0
        var peak = 0
        var finished = 0
        var order: [Int] = []
    }

    func testNeverAdmitsTwoJobsAtOnce() async {
        let gate = MainActorSerialGate()
        let counters = Counters()

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<6 {
                group.addTask { @MainActor in
                    await gate.acquire()
                    counters.holders += 1
                    counters.peak = max(counters.peak, counters.holders)
                    counters.order.append(index)
                    await Task.yield()
                    counters.holders -= 1
                    counters.finished += 1
                    gate.release()
                }
            }
        }

        XCTAssertEqual(counters.peak, 1)
        XCTAssertEqual(counters.finished, 6)
        XCTAssertEqual(Set(counters.order), Set(0..<6))
    }

    func testAJobThatWaitedRunsOnlyAfterTheHolderReleases() async {
        let gate = MainActorSerialGate()
        let counters = Counters()
        await gate.acquire()
        let waiter = Task { @MainActor in
            await gate.acquire()
            counters.order.append(2)
            gate.release()
        }

        await Task.yield()
        await Task.yield()
        counters.order.append(1)
        gate.release()
        await waiter.value

        XCTAssertEqual(counters.order, [1, 2])
    }

    func testReleasingWithNoWaitersReopensTheGate() async {
        let gate = MainActorSerialGate()

        await gate.acquire()
        gate.release()
        await gate.acquire()
        gate.release()
        await gate.acquire()
        gate.release()
    }
}
