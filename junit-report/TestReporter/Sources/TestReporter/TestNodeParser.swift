//
//  TestNodeParser.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Parses Xcode test nodes into JUnit test suites.
struct TestNodeParser: Sendable {
  /// Crash logs attached to the tests. A test that crashed its host process only
  /// reports "Crash: <process>"; its crash log adds the exception and the stack.
  var crashLogs = CrashLogIndex.empty
  var crashLogFormatter = CrashLogFormatter()

  /// Parses the root test result and returns JUnit test suites.
  func parse(_ testResult: XcodeTestResult) -> JUnitTestSuites {
    var suites = JUnitTestSuites()

    for node in testResult.testNodes {
      parseNode(node, path: [], suites: &suites)
    }

    return suites
  }

  /// Recursively parses a test node.
  /// - Parameters:
  ///   - node: The test node to parse
  ///   - path: Current path of suite names
  ///   - suites: The test suites to add test cases to
  private func parseNode(
    _ node: TestNode,
    path: [String],
    suites: inout JUnitTestSuites
  ) {
    switch node.nodeType {
    case .testPlan, .unknown:
      // Keep the path and look for test cases below. An unknown type may be a
      // grouping node added by a newer Xcode, so its test cases are not dropped.
      for child in node.children ?? [] {
        parseNode(child, path: path, suites: &suites)
      }

    case .unitTestBundle, .uiTestBundle:
      // Start path with bundle name
      let newPath = [node.name]
      for child in node.children ?? [] {
        parseNode(child, path: newPath, suites: &suites)
      }

    case .testSuite:
      // Append suite name to path
      let newPath = path + [node.name]
      for child in node.children ?? [] {
        parseNode(child, path: newPath, suites: &suites)
      }

    case .testCase:
      // Create test case
      let classname = path.joined(separator: ".")
      let children = node.children ?? []
      // Attachments are recorded per test, so every failed argument of a
      // parameterized test gets the crash logs of that test.
      let crashLogs = crashLogs.crashLogs(for: node)

      // Check if this is a parameterized test (has Arguments children)
      let argumentNodes = children.filter { $0.nodeType == .arguments }

      if !argumentNodes.isEmpty {
        // Parameterized test - create a test case for each argument
        for argNode in argumentNodes {
          let testCase = createTestCase(
            classname: classname,
            name: "\(node.name) \(argNode.name)",
            result: argNode.result,
            duration: argNode.durationInSeconds ?? 0,
            failureMessages: extractFailureMessages(from: argNode.children ?? []),
            crashLogs: crashLogs
          )
          addTestCase(testCase, suiteName: classname, suites: &suites)
        }
      } else {
        // Regular test case
        let testCase = createTestCase(
          classname: classname,
          name: node.name,
          result: node.result,
          duration: node.durationInSeconds ?? 0,
          failureMessages: extractFailureMessages(from: children),
          crashLogs: crashLogs
        )
        addTestCase(testCase, suiteName: classname, suites: &suites)
      }

    case .arguments, .failureMessage:
      // These are handled in testCase processing
      break

    case .device, .testPlanConfiguration, .repetition, .testCaseRun,
      .sourceCodeReference, .attachment, .expression, .testValue,
      .runtimeWarning, .skipMessage, .expectedFailure:
      // Details of a test case that the JUnit report doesn't carry
      break
    }
  }

  /// Creates a JUnit test case from parsed data.
  private func createTestCase(
    classname: String,
    name: String,
    result: TestNode.TestResult?,
    duration: Double,
    failureMessages: [String],
    crashLogs: [CrashLog]
  ) -> JUnitTestCase {
    var testCase = JUnitTestCase(
      classname: classname,
      name: name,
      time: duration
    )

    switch result {
    case .failed:
      let message = failureMessages.joined(separator: "\n")
      testCase.failure = makeFailure(
        message: message.isEmpty ? "Test failed" : message,
        crashLogs: crashLogs
      )
    case .skipped:
      testCase.skipped = true
    case .passed, .expectedFailure, .unknown, .none:
      // `.unknown` carries no verdict, so it is reported like a missing result
      break
    }

    return testCase
  }

  /// Builds the failure of a test case, adding what its crash logs say.
  ///
  /// The message gains one line per crash log, naming the exception and where it was
  /// raised. The body repeats the message and adds the stack of the crashed thread.
  /// Without crash logs the failure is the message alone.
  private func makeFailure(message: String, crashLogs: [CrashLog]) -> JUnitFailure {
    guard !crashLogs.isEmpty else {
      return JUnitFailure(message: message)
    }

    let headlines = crashLogs.compactMap(crashLogFormatter.headline(for:))
    let fullMessage = ([message] + headlines).joined(separator: "\n")
    let details = ([fullMessage] + crashLogs.map(crashLogFormatter.details(for:)))
      .joined(separator: "\n\n")
    return JUnitFailure(message: fullMessage, details: details)
  }

  /// Extracts failure messages from child nodes.
  private func extractFailureMessages(from nodes: [TestNode]) -> [String] {
    nodes.compactMap { node -> String? in
      if node.nodeType == .failureMessage {
        return node.name
      }
      return nil
    }
  }

  /// Adds a test case to the appropriate suite, creating the suite if needed.
  private func addTestCase(
    _ testCase: JUnitTestCase,
    suiteName: String,
    suites: inout JUnitTestSuites
  ) {
    if let index = suites.suites.firstIndex(where: { $0.name == suiteName }) {
      suites.suites[index].testCases.append(testCase)
    } else {
      var suite = JUnitTestSuite(name: suiteName)
      suite.testCases.append(testCase)
      suites.suites.append(suite)
    }
  }
}
