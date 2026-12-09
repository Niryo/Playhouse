import Foundation
import XCTest
@testable import PlayhouseCore

/// The conversation shows at most 12 todos; finishing the top ones reveals the bottom ones.
final class TaskTodoWindowTests: XCTestCase {
    private func todos(_ count: Int, done: Set<Int> = [], cancelled: Set<Int> = [], inProgress: Set<Int> = []) -> [TaskTodo] {
        (1...count).map { id in
            let status: TaskTodoStatus = done.contains(id) ? .completed : cancelled.contains(id) ? .cancelled : inProgress.contains(id) ? .inProgress : .pending
            return TaskTodo(id: id, title: "Step \(id)", status: status)
        }
    }

    func testShortListShowsEveryTodoIncludingDoneOnes() {
        let window = TaskTodoWindow(todos(5, done: [1], cancelled: [2]))
        XCTAssertEqual(window.shown.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(window.moreCount, 0)
    }

    func testLongListShowsTheFirstTwelveAndCountsTheRest() {
        let window = TaskTodoWindow(todos(16))
        XCTAssertEqual(window.shown.map(\.id), Array(1...12))
        XCTAssertEqual(window.moreCount, 4)
    }

    func testDoneTodosMakeRoomForTheOnesBelow() {
        let window = TaskTodoWindow(todos(16, done: [1, 3], cancelled: [2]))
        XCTAssertEqual(window.shown.map(\.id), Array(4...15))
        XCTAssertEqual(window.moreCount, 1)
    }

    func testOnlyAsManyDoneTodosDropAsTheListOverflows() {
        let window = TaskTodoWindow(todos(14, done: [1, 2, 3, 5]))
        XCTAssertEqual(window.shown.map(\.id), Array(3...14), "Todos 1 and 2 make room; 3 and 5 stay, done.")
        XCTAssertEqual(window.moreCount, 0)
    }

    func testDoneTodosDropOutOfOrderToo() {
        let window = TaskTodoWindow(todos(13, done: [7]))
        XCTAssertEqual(window.shown.map(\.id), Array(1...13).filter { $0 != 7 })
        XCTAssertEqual(window.moreCount, 0)
    }

    func testInProgressTodosNeverDropLikeDoneOnes() {
        let window = TaskTodoWindow(todos(14, done: [3, 4], inProgress: [1, 2]))
        XCTAssertEqual(window.shown.map(\.id), [1, 2] + Array(5...14), "Only the done todos 3 and 4 make room.")
        XCTAssertEqual(window.moreCount, 0)
    }
}
