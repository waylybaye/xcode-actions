//
//  SwiftTestingEventParserTests.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation
import Testing

@testable import TestReporter

@Suite("SwiftTestingEventParser")
struct SwiftTestingEventParserTests {

  @Suite("Given basic test structure")
  struct BasicStructure {
    // Test definition and execution events for a simple passing test
    let simpleTestJSON = """
      {"kind":"test","payload":{"displayName":"MyTests","id":"MyModule.MyTests","kind":"suite","name":"MyTests"},"version":0}
      {"kind":"test","payload":{"displayName":"should pass","id":"MyModule.MyTests/testPass()/MyTests.swift:10:5","isParameterized":false,"kind":"function","name":"testPass()"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testPass()/MyTests.swift:10:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"pass","text":"Test passed"}],"testID":"MyModule.MyTests/testPass()/MyTests.swift:10:5"},"version":0}
      """

    @Test("it should parse test displayName correctly")
    func parseDisplayName() throws {
      let parser = SwiftTestingEventParser()
      let data = simpleTestJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalTests == 1, "should have 1 test")
      #expect(suites.suites.count == 1, "should have 1 suite")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.name == "should pass", "name should use displayName")
      #expect(testCase.classname == "MyModule.MyTests", "classname should be suite path")
    }

    @Test("it should calculate test duration from events")
    func calculateDuration() throws {
      let parser = SwiftTestingEventParser()
      let data = simpleTestJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.time > 0, "duration should be positive")
      #expect(testCase.time < 1.0, "duration should be less than 1 second")
    }
  }

  @Suite("Given failed test")
  struct FailedTest {
    let failedTestJSON = """
      {"kind":"test","payload":{"displayName":"should fail","id":"MyModule.MyTests/testFail()/MyTests.swift:20:5","isParameterized":false,"kind":"function","name":"testFail()"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testFail()/MyTests.swift:20:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"kind":"issueRecorded","messages":[{"symbol":"fail","text":"Expected true but got false"}],"testID":"MyModule.MyTests/testFail()/MyTests.swift:20:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"fail","text":"Test failed"}],"testID":"MyModule.MyTests/testFail()/MyTests.swift:20:5"},"version":0}
      """

    @Test("it should capture failure message")
    func captureFailure() throws {
      let parser = SwiftTestingEventParser()
      let data = failedTestJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalFailures == 1, "should have 1 failure")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.failure != nil, "should have failure")
      #expect(
        testCase.failure?.message.contains("Expected true but got false") == true,
        "should contain failure message"
      )
    }
  }

  @Suite("Given test marked with withKnownIssue")
  struct KnownIssue {
    /// 取自真实 event stream：`withKnownIssue` 包裹的用例，
    /// issueRecorded 带 `isFailure: false` / `isKnown: true`，testEnded 的 symbol 为 `passWithKnownIssue`
    let knownIssueJSON = """
      {"kind":"test","payload":{"displayName":"should hit expired subscription","id":"MyModule.MyTests/testKnown()/MyTests.swift:40:5","isParameterized":false,"kind":"function","name":"testKnown()"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"issue":{"isFailure":false,"isKnown":true,"severity":"error"},"kind":"issueRecorded","messages":[{"symbol":"passWithKnownIssue","text":"Caught error: subscription_required"}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"passWithKnownIssue","text":"Test passed after 0.1 seconds with 1 known issue."}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
      """

    @Test("it should not count a known issue as a failure")
    func knownIssueIsNotFailure() throws {
      let parser = SwiftTestingEventParser()
      let data = knownIssueJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalTests == 1, "should have 1 test")
      #expect(suites.totalFailures == 0, "known issue should not be reported as a failure")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.failure == nil, "test with only known issues should carry no failure element")
    }

    /// Swift 6.2 的 event stream 只给 `isKnown`，没有 `isFailure`
    @Test("it should recognize a known issue reported without isFailure")
    func knownIssueWithoutIsFailure() throws {
      let legacyKnownJSON = """
        {"kind":"test","payload":{"displayName":"should hit expired subscription","id":"MyModule.MyTests/testKnown()/MyTests.swift:40:5","isParameterized":false,"kind":"function","name":"testKnown()"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"issue":{"isKnown":true},"kind":"issueRecorded","messages":[{"symbol":"passWithKnownIssue","text":"Caught error: subscription_required"}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"passWithKnownIssue","text":"Test passed with 1 known issue."}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        """

      let parser = SwiftTestingEventParser()
      let suites = try parser.parse(legacyKnownJSON.data(using: .utf8)!)

      #expect(suites.totalFailures == 0, "isKnown alone should be enough to skip the failure")
    }

    /// 连 issue 详情都没有时，仍能靠 message symbol 认出已知问题
    @Test("it should fall back to the passWithKnownIssue symbol")
    func knownIssueBySymbolOnly() throws {
      let symbolOnlyJSON = """
        {"kind":"test","payload":{"displayName":"should hit expired subscription","id":"MyModule.MyTests/testKnown()/MyTests.swift:40:5","isParameterized":false,"kind":"function","name":"testKnown()"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"kind":"issueRecorded","messages":[{"symbol":"passWithKnownIssue","text":"Caught error: subscription_required"}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"passWithKnownIssue","text":"Test passed with 1 known issue."}],"testID":"MyModule.MyTests/testKnown()/MyTests.swift:40:5"},"version":0}
        """

      let parser = SwiftTestingEventParser()
      let suites = try parser.parse(symbolOnlyJSON.data(using: .utf8)!)

      #expect(suites.totalFailures == 0, "passWithKnownIssue symbol should skip the failure")
    }

    /// 真实失败没有任何已知问题标识，必须照常记为失败，避免漏报
    @Test("it should still count a real failure as a failure")
    func issueWithoutDetailStaysFailure() throws {
      let legacyJSON = """
        {"kind":"test","payload":{"displayName":"should fail","id":"MyModule.MyTests/testLegacy()/MyTests.swift:50:5","isParameterized":false,"kind":"function","name":"testLegacy()"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testLegacy()/MyTests.swift:50:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"kind":"issueRecorded","messages":[{"symbol":"fail","text":"Expected true but got false"}],"testID":"MyModule.MyTests/testLegacy()/MyTests.swift:50:5"},"version":0}
        {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"fail","text":"Test failed"}],"testID":"MyModule.MyTests/testLegacy()/MyTests.swift:50:5"},"version":0}
        """

      let parser = SwiftTestingEventParser()
      let suites = try parser.parse(legacyJSON.data(using: .utf8)!)

      #expect(suites.totalFailures == 1, "issue without isFailure detail should stay a failure")
    }
  }

  @Suite("Given parameterized test")
  struct ParameterizedTest {
    let parameterizedJSON = """
      {"kind":"test","payload":{"_testCases":[{"displayName":"\\"Hello\\"","id":"case1"},{"displayName":"\\"World\\"","id":"case2"}],"displayName":"should greet","id":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5","isParameterized":true,"kind":"function","name":"testGreet(name:)"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"Hello\\"","id":"case1"},"instant":{"absolute":100.01,"since1970":1000000.01},"kind":"testCaseStarted","messages":[],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"Hello\\"","id":"case1"},"instant":{"absolute":100.02,"since1970":1000000.02},"kind":"testCaseEnded","messages":[],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"World\\"","id":"case2"},"instant":{"absolute":100.03,"since1970":1000000.03},"kind":"testCaseStarted","messages":[],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"World\\"","id":"case2"},"instant":{"absolute":100.04,"since1970":1000000.04},"kind":"testCaseEnded","messages":[],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"kind":"testEnded","messages":[{"symbol":"pass","text":"Test passed"}],"testID":"MyModule.MyTests/testGreet(name:)/MyTests.swift:30:5"},"version":0}
      """

    @Test("it should create separate test cases for each argument")
    func separateTestCases() throws {
      let parser = SwiftTestingEventParser()
      let data = parameterizedJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalTests == 2, "should have 2 tests (one per argument)")

      let testCases = suites.suites[0].testCases
      #expect(testCases[0].name.contains("Hello"), "first test should include Hello")
      #expect(testCases[1].name.contains("World"), "second test should include World")
    }

    @Test("it should include displayName with test case argument")
    func includeDisplayNameWithArgument() throws {
      let parser = SwiftTestingEventParser()
      let data = parameterizedJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      let testCases = suites.suites[0].testCases
      #expect(
        testCases[0].name == "should greet [\"Hello\"]",
        "should format as 'displayName [argument]'"
      )
      #expect(
        testCases[1].name == "should greet [\"World\"]",
        "should format as 'displayName [argument]'"
      )
    }
  }

  @Suite("Given nested suites")
  struct NestedSuites {
    let nestedJSON = """
      {"kind":"test","payload":{"displayName":"Outer Suite","id":"MyModule.OuterTests","kind":"suite","name":"OuterTests"},"version":0}
      {"kind":"test","payload":{"displayName":"Inner Suite","id":"MyModule.OuterTests/InnerTests","kind":"suite","name":"InnerTests"},"version":0}
      {"kind":"test","payload":{"displayName":"should work","id":"MyModule.OuterTests/InnerTests/testNested()/Tests.swift:50:5","isParameterized":false,"kind":"function","name":"testNested()"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.OuterTests/InnerTests/testNested()/Tests.swift:50:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"pass","text":"Test passed"}],"testID":"MyModule.OuterTests/InnerTests/testNested()/Tests.swift:50:5"},"version":0}
      """

    @Test("it should build correct suite path for nested suites")
    func nestedSuitePath() throws {
      let parser = SwiftTestingEventParser()
      let data = nestedJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      let testCase = suites.suites[0].testCases[0]
      #expect(
        testCase.classname == "MyModule.OuterTests",
        "classname should be top-level suite only for grouping"
      )
      #expect(
        testCase.name == "Inner Suite / should work",
        "name should include nested suite displayNames"
      )
    }
  }

  @Suite("Given mixed stderr output")
  struct MixedOutput {
    let mixedJSON = """
      Building for debugging...
      Build complete!
      {"kind":"test","payload":{"displayName":"should work","id":"MyModule.MyTests/test()/Test.swift:10:5","isParameterized":false,"kind":"function","name":"test()"},"version":0}
      Some warning message
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/test()/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[{"symbol":"pass","text":"Test passed"}],"testID":"MyModule.MyTests/test()/Test.swift:10:5"},"version":0}
      """

    @Test("it should skip non-JSON lines gracefully")
    func skipNonJSONLines() throws {
      let parser = SwiftTestingEventParser()
      let data = mixedJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalTests == 1, "should parse test despite non-JSON lines")
    }
  }

  @Suite("Given skipped test")
  struct SkippedTest {
    let skippedJSON = """
      {"kind":"test","payload":{"displayName":"should be skipped","id":"MyModule.MyTests/testSkip()/Test.swift:10:5","isParameterized":false,"kind":"function","name":"testSkip()"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testSkip()/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testSkipped","messages":[{"symbol":"skip","text":"Test skipped"}],"testID":"MyModule.MyTests/testSkip()/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.1,"since1970":1000000.1},"kind":"testEnded","messages":[],"testID":"MyModule.MyTests/testSkip()/Test.swift:10:5"},"version":0}
      """

    @Test("it should mark test as skipped")
    func markSkipped() throws {
      let parser = SwiftTestingEventParser()
      let data = skippedJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalSkipped == 1, "should have 1 skipped test")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.skipped == true, "test should be marked as skipped")
      #expect(testCase.failure == nil, "skipped test should not have failure")
    }
  }

  @Suite("Given parameterized test with failure")
  struct ParameterizedTestFailure {
    let paramFailJSON = """
      {"kind":"test","payload":{"_testCases":[{"displayName":"\\"pass\\"","id":"case1"},{"displayName":"\\"fail\\"","id":"case2"}],"displayName":"should validate","id":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5","isParameterized":true,"kind":"function","name":"testValidate(input:)"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.0,"since1970":1000000.0},"kind":"testStarted","messages":[],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"pass\\"","id":"case1"},"instant":{"absolute":100.01,"since1970":1000000.01},"kind":"testCaseStarted","messages":[],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"pass\\"","id":"case1"},"instant":{"absolute":100.02,"since1970":1000000.02},"kind":"testCaseEnded","messages":[],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"fail\\"","id":"case2"},"instant":{"absolute":100.03,"since1970":1000000.03},"kind":"testCaseStarted","messages":[],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"fail\\"","id":"case2"},"instant":{"absolute":100.035,"since1970":1000000.035},"kind":"issueRecorded","messages":[{"symbol":"fail","text":"Validation failed"}],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"_testCase":{"displayName":"\\"fail\\"","id":"case2"},"instant":{"absolute":100.04,"since1970":1000000.04},"kind":"testCaseEnded","messages":[],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      {"kind":"event","payload":{"instant":{"absolute":100.05,"since1970":1000000.05},"kind":"testEnded","messages":[{"symbol":"fail","text":"Test failed"}],"testID":"MyModule.MyTests/testValidate(input:)/Test.swift:10:5"},"version":0}
      """

    @Test("it should capture failure for specific test case")
    func captureTestCaseFailure() throws {
      let parser = SwiftTestingEventParser()
      let data = paramFailJSON.data(using: .utf8)!
      let suites = try parser.parse(data)

      #expect(suites.totalTests == 2, "should have 2 tests")
      #expect(suites.totalFailures == 1, "should have 1 failure")

      let testCases = suites.suites[0].testCases
      let passCase = testCases.first { $0.name.contains("pass") }
      let failCase = testCases.first { $0.name.contains("fail") }

      #expect(passCase?.failure == nil, "passing case should not have failure")
      #expect(failCase?.failure != nil, "failing case should have failure")
      #expect(
        failCase?.failure?.message.contains("Validation failed") == true,
        "failure message should be captured"
      )
    }
  }
}
