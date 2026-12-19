//
//  SwiftTestingRepetitionTests.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation
import Testing

@testable import TestReporter

/// `swift test --maximum-repetitions N --repeat-until pass` 重复执行用例时的判定。
///
/// 事件数据按 Swift 6.4 实测的事件流（version "6.4.0"）裁剪而来：
/// `testCaseStarted` / `issueRecorded` 带 `iteration`，但参数化用例的事件不带 `_testCase`，
/// 定义里也没有 `_testCases`，各个参数 case 全部折叠在同一个 testID 下。
@Suite("SwiftTestingEventParser with repetitions")
struct SwiftTestingRepetitionTests {

  @Suite("Given a test that fails once and passes on retry")
  struct RetryPasses {
    let json = EventStream.lines(
      testID: "Demo.RetryTests/flaky()/RetryTests.swift:11:4",
      events: [
        .caseStarted(iteration: 1),
        .issue(iteration: 1, text: "flaky attempt 1"),
        .caseEnded(iteration: 1),
        .caseStarted(iteration: 2),
        .caseEnded(iteration: 2),
        .testEnded(symbol: "pass"),
      ]
    )

    @Test("it should report a test that passed on retry as passed")
    func passedOnRetry() throws {
      // 基线：同样的事件去掉 iteration（旧事件流）时，保持原来「出现过失败 issue 就判失败」的行为
      let baseline = try SwiftTestingEventParser().parse(EventStream.removingIterations(json))
      #expect(baseline.totalFailures == 1, "stream without iteration should keep the old verdict")

      let suites = try SwiftTestingEventParser().parse(Data(json.utf8))
      #expect(suites.totalTests == 1, "should have 1 test")
      #expect(suites.totalFailures == 0, "test passed on retry should not be a failure")
      #expect(suites.suites[0].testCases[0].failure == nil, "should carry no failure element")
    }
  }

  @Suite("Given a test that still fails on retry")
  struct RetryStillFails {
    let json = EventStream.lines(
      testID: "Demo.RetryTests/alwaysFails()/RetryTests.swift:8:4",
      events: [
        .caseStarted(iteration: 1),
        .issue(iteration: 1, text: "always attempt 1"),
        .caseEnded(iteration: 1),
        .caseStarted(iteration: 2),
        .issue(iteration: 2, text: "always attempt 2"),
        .caseEnded(iteration: 2),
        .testEnded(symbol: "fail"),
      ]
    )

    @Test("it should report the failure message of the last iteration")
    func failureFromLastIteration() throws {
      let suites = try SwiftTestingEventParser().parse(Data(json.utf8))
      #expect(suites.totalFailures == 1, "test failing every iteration should be a failure")

      let message = suites.suites[0].testCases[0].failure?.message ?? ""
      #expect(message.contains("always attempt 2"), "message should come from iteration 2: \(message)")
      #expect(!message.contains("always attempt 1"), "message should not come from iteration 1: \(message)")
    }
  }

  @Suite("Given a parameterized test whose cases are folded under one testID")
  struct FoldedParameterized {
    static let testID = "Demo.RetryTests/parameterized(value:)/RetryTests.swift:24:4"

    @Test("it should pass when only one case failed and then passed on retry")
    func onlyOneCaseRetried() throws {
      // 参数 1 通过；参数 2 第一次失败、重试通过；参数 3 通过
      let json = EventStream.lines(
        testID: Self.testID,
        isParameterized: true,
        events: [
          .caseStarted(iteration: 1),
          .caseEnded(iteration: 1),
          .caseStarted(iteration: 1),
          .issue(iteration: 1, text: "value 2 attempt 1"),
          .caseEnded(iteration: 1),
          .caseStarted(iteration: 2),
          .caseEnded(iteration: 2),
          .caseStarted(iteration: 1),
          .caseEnded(iteration: 1),
          .testEnded(symbol: "pass"),
        ]
      )

      let suites = try SwiftTestingEventParser().parse(Data(json.utf8))
      #expect(suites.totalTests == 1, "folded cases should stay one JUnit test case")
      #expect(suites.totalFailures == 0, "case passed on retry should not fail the test")
    }

    @Test("it should fail when another case still fails after its retry")
    func anotherCaseStillFails() throws {
      // 参数 1 两次都失败；随后参数 2 第一次失败、重试通过。
      // 参数 2 的重试不能抹掉参数 1 的最终失败，失败信息也应来自参数 1 的最后一次执行。
      let json = EventStream.lines(
        testID: Self.testID,
        isParameterized: true,
        events: [
          .caseStarted(iteration: 1),
          .issue(iteration: 1, text: "value 1 attempt 1"),
          .caseEnded(iteration: 1),
          .caseStarted(iteration: 2),
          .issue(iteration: 2, text: "value 1 attempt 2"),
          .caseEnded(iteration: 2),
          .caseStarted(iteration: 1),
          .issue(iteration: 1, text: "value 2 attempt 1"),
          .caseEnded(iteration: 1),
          .caseStarted(iteration: 2),
          .caseEnded(iteration: 2),
          .testEnded(symbol: "fail"),
        ]
      )

      let suites = try SwiftTestingEventParser().parse(Data(json.utf8))
      #expect(suites.totalFailures == 1, "a case failing every iteration should fail the test")

      let message = suites.suites[0].testCases[0].failure?.message ?? ""
      #expect(message.contains("value 1 attempt 2"), "message should come from the final failure: \(message)")
    }
  }

  @Suite("Given a parameterized test whose events carry _testCase and iteration")
  struct IdentifiedParameterized {
    @Test("it should judge each case by its last iteration")
    func eachCaseByLastIteration() throws {
      let testID = "Demo.RetryTests/greet(name:)/RetryTests.swift:30:4"
      let definition = #"{"kind":"test","payload":{"_testCases":[{"displayName":"\"a\"","id":"case-a"},{"displayName":"\"b\"","id":"case-b"}],"displayName":"greet","id":"\#(testID)","isParameterized":true,"kind":"function","name":"greet(name:)"},"version":"6.4.0"}"#
      let caseA = #""_testCase":{"displayName":"\"a\"","id":"case-a"},"#
      let caseB = #""_testCase":{"displayName":"\"b\"","id":"case-b"},"#
      // case a 第一次失败、重试通过；case b 两次都失败
      let events = [
        #"{"kind":"event","payload":{\#(caseA)"iteration":1,"kind":"testCaseStarted","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseA)"iteration":1,"kind":"issueRecorded","messages":[{"symbol":"fail","text":"a attempt 1"}],"testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseA)"iteration":1,"kind":"testCaseEnded","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseA)"iteration":2,"kind":"testCaseStarted","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseA)"iteration":2,"kind":"testCaseEnded","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":1,"kind":"testCaseStarted","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":1,"kind":"issueRecorded","messages":[{"symbol":"fail","text":"b attempt 1"}],"testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":1,"kind":"testCaseEnded","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":2,"kind":"testCaseStarted","testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":2,"kind":"issueRecorded","messages":[{"symbol":"fail","text":"b attempt 2"}],"testID":"\#(testID)"},"version":"6.4.0"}"#,
        #"{"kind":"event","payload":{\#(caseB)"iteration":2,"kind":"testCaseEnded","testID":"\#(testID)"},"version":"6.4.0"}"#,
      ]
      let json = ([definition] + events).joined(separator: "\n")

      let suites = try SwiftTestingEventParser().parse(Data(json.utf8))
      let testCases = suites.suites[0].testCases
      let caseAResult = testCases.first { $0.name.contains("\"a\"") }
      let caseBResult = testCases.first { $0.name.contains("\"b\"") }

      #expect(caseAResult?.failure == nil, "case a passed on retry and should not fail")
      #expect(
        caseBResult?.failure?.message.contains("b attempt 2") == true,
        "case b should fail with its last iteration's message"
      )
    }
  }
}

// MARK: - Fixture builder

/// 按 Swift 6.4 事件流的形态拼出 JSON Lines，省去在每个用例里手写整行 JSON。
private enum EventStream {
  enum Event {
    case caseStarted(iteration: Int)
    case caseEnded(iteration: Int)
    case issue(iteration: Int, text: String)
    case testEnded(symbol: String)
  }

  static func lines(testID: String, isParameterized: Bool = false, events: [Event]) -> String {
    let definition =
      #"{"kind":"test","payload":{"displayName":"demo","id":"\#(testID)","isParameterized":\#(isParameterized),"kind":"function","name":"demo()"},"version":"6.4.0"}"#
    let started =
      #"{"kind":"event","payload":{"instant":{"since1970":1000.0},"kind":"testStarted","messages":[],"testID":"\#(testID)"},"version":"6.4.0"}"#

    let eventLines = events.map { event -> String in
      switch event {
      case .caseStarted(let iteration):
        return eventLine(testID: testID, kind: "testCaseStarted", iteration: iteration, messages: "[]")
      case .caseEnded(let iteration):
        return eventLine(testID: testID, kind: "testCaseEnded", iteration: iteration, messages: "[]")
      case .issue(let iteration, let text):
        return eventLine(
          testID: testID,
          kind: "issueRecorded",
          iteration: iteration,
          messages: #"[{"symbol":"fail","text":"\#(text)"}]"#,
          extra: #""issue":{"isFailure":true,"isKnown":false,"severity":"error"},"#
        )
      case .testEnded(let symbol):
        return
          #"{"kind":"event","payload":{"instant":{"since1970":1001.0},"kind":"testEnded","messages":[{"symbol":"\#(symbol)","text":"Test \#(symbol)"}],"testID":"\#(testID)"},"version":"6.4.0"}"#
      }
    }

    return ([definition, started] + eventLines).joined(separator: "\n")
  }

  /// 去掉所有 `"iteration":N,`，得到等价的旧事件流，用作基线对照。
  static func removingIterations(_ json: String) -> Data {
    let stripped = json.replacingOccurrences(
      of: #""iteration":\d+,"#,
      with: "",
      options: .regularExpression
    )
    return Data(stripped.utf8)
  }

  private static func eventLine(
    testID: String,
    kind: String,
    iteration: Int,
    messages: String,
    extra: String = ""
  ) -> String {
    #"{"kind":"event","payload":{\#(extra)"instant":{"since1970":1000.5},"iteration":\#(iteration),"kind":"\#(kind)","messages":\#(messages),"testID":"\#(testID)"},"version":"6.4.0"}"#
  }
}
