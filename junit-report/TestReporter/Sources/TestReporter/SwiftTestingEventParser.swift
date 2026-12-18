//
//  SwiftTestingEventParser.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Parses Swift Testing JSON event stream into JUnit test suites.
///
/// The input format is JSON Lines where each line is a `SwiftTestingRecord`.
/// Records with `kind: "test"` define tests (suites/functions).
/// Records with `kind: "event"` track test execution (start/end/skip).
struct SwiftTestingEventParser: Sendable {

  /// Parses JSON Lines data into JUnit test suites.
  /// - Parameter data: JSON Lines data (one JSON object per line)
  /// - Returns: JUnit test suites
  func parse(_ data: Data) throws -> JUnitTestSuites {
    guard let content = String(data: data, encoding: .utf8) else {
      throw ReporterError.invalidJSON("Cannot decode data as UTF-8")
    }

    let lines = content.components(separatedBy: .newlines)
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

    return try parse(lines: lines)
  }

  /// Parses multiple JSON event files into JUnit test suites.
  /// - Parameter files: URLs to JSON event files
  /// - Returns: Combined JUnit test suites
  func parse(files: [URL]) throws -> JUnitTestSuites {
    var allLines: [String] = []

    for file in files {
      let data = try Data(contentsOf: file)
      guard let content = String(data: data, encoding: .utf8) else {
        throw ReporterError.invalidJSON("Cannot decode \(file.path) as UTF-8")
      }
      let lines = content.components(separatedBy: .newlines)
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      allLines.append(contentsOf: lines)
    }

    return try parse(lines: allLines)
  }

  /// Parses JSON Lines strings into JUnit test suites.
  private func parse(lines: [String]) throws -> JUnitTestSuites {
    let decoder = JSONDecoder()

    // Collect test definitions and events
    var testDefinitions: [String: TestDefinition] = [:]  // id -> definition
    var suiteDisplayNames: [String: String] = [:]  // suite id -> displayName
    var testCaseStarts: [TestCaseKey: Double] = [:]  // (testID, caseID) -> start time
    var testStarts: [String: Double] = [:]  // testID -> start time
    var testResults: [String: TestExecutionResult] = [:]  // testID -> result
    var testCaseResults: [TestCaseKey: TestCaseResult] = [:]  // (testID, caseID) -> result
    // 被重复执行过（出现过 iteration > 1）的用例，见 testEnded 分支的说明
    var repeatedTestIDs: Set<String> = []

    for line in lines {
      guard let lineData = line.data(using: .utf8) else { continue }

      let record: SwiftTestingRecord
      do {
        record = try decoder.decode(SwiftTestingRecord.self, from: lineData)
      } catch {
        // Skip lines that cannot be parsed (might be stderr output mixed in)
        continue
      }

      switch record.kind {
      case .test:
        if case .test(let payload) = record.payload,
          let id = payload.id
        {
          let displayName = payload.displayName ?? payload.name ?? id
          let kind = payload.kind ?? .function

          // Collect suite displayNames for building nested test names
          if kind == .suite {
            suiteDisplayNames[id] = displayName
          }

          testDefinitions[id] = TestDefinition(
            id: id,
            displayName: displayName,
            name: payload.name ?? id,
            kind: kind,
            isParameterized: payload.isParameterized ?? false,
            testCases: payload._testCases ?? [],
            sourceLocation: payload.sourceLocation
          )
        }

      case .event:
        if case .event(let payload) = record.payload,
          let eventKind = payload.kind
        {
          let timestamp = payload.instant?.since1970 ?? 0

          if let testID = payload.testID, let iteration = payload.iteration, iteration > 1 {
            repeatedTestIDs.insert(testID)
          }

          switch eventKind {
          case .testStarted:
            if let testID = payload.testID {
              testStarts[testID] = timestamp
            }

          case .testEnded:
            if let testID = payload.testID {
              let startTime = testStarts[testID] ?? timestamp
              let duration = timestamp - startTime
              // 带已知问题通过时 symbol 为 passWithKnownIssue，同样算通过
              let passed = payload.messages?.first(where: {
                $0.symbol == "pass" || $0.symbol == "passWithKnownIssue"
              }) != nil
              let failed = payload.messages?.first(where: { $0.symbol == "fail" }) != nil

              // Preserve failure message from issueRecorded if available
              let existingResult = testResults[testID]
              let failureMessage =
                existingResult?.failureMessage
                ?? (failed ? payload.messages?.first(where: { $0.symbol == "fail" })?.text : nil)

              // 用 `--maximum-repetitions` 重复执行时，事件流会保留每一次 iteration 的 issue，
              // 而重试通过的用例 Swift Testing 最终判为通过（testEnded 的 symbol 为 pass）。
              // 这时只能以 testEnded 为准：6.4 的事件流里参数化用例的各个 case 不带
              // `_testCase` 标识，全都折叠在同一个 testID 下，无法按 case 判断「最后一次」。
              // 没被重复执行过的用例保持原判定。
              let finallyPassed: Bool
              if repeatedTestIDs.contains(testID) {
                finallyPassed = passed && !failed
              } else {
                finallyPassed = (passed && !failed) && existingResult?.failureMessage == nil
              }

              testResults[testID] = TestExecutionResult(
                duration: duration,
                passed: finallyPassed,
                failureMessage: finallyPassed ? nil : failureMessage,
                skipped: existingResult?.skipped ?? false
              )
            }

          case .testCaseStarted:
            if let testID = payload.testID,
              let testCase = payload._testCase
            {
              let key = TestCaseKey(testID: testID, caseID: testCase.id)
              testCaseStarts[key] = timestamp

              // 同一个参数 case 开始新的 iteration：之前记下的失败已被这次重跑取代，
              // 最终结果以最后一次 iteration 为准。
              if let iteration = payload.iteration, iteration > 1 {
                testCaseResults[key]?.passed = true
                testCaseResults[key]?.failureMessage = nil
              }
            }

          case .testCaseEnded:
            if let testID = payload.testID,
              let testCase = payload._testCase
            {
              let key = TestCaseKey(testID: testID, caseID: testCase.id)
              let startTime = testCaseStarts[key] ?? timestamp
              let duration = timestamp - startTime

              // Preserve failure message from issueRecorded if available
              let existingResult = testCaseResults[key]
              testCaseResults[key] = TestCaseResult(
                testCase: testCase,
                duration: duration,
                passed: existingResult?.passed ?? true,
                failureMessage: existingResult?.failureMessage
              )
            }

          case .issueRecorded:
            // Handle test failures
            // 已知问题（withKnownIssue）与 warning 级问题不该判为失败。
            // issue 详情的字段随 Swift 版本变化，故再以 message symbol 兜底——
            // `passWithKnownIssue` 是各版本都会给出的稳定标识。
            let isNonFailingIssue =
              payload.issue?.isNonFailing == true
              || payload.messages?.contains { $0.symbol == "passWithKnownIssue" } == true
            if isNonFailingIssue {
              break
            }

            if let testID = payload.testID {
              let failureMessage =
                payload.messages?.map { $0.text ?? "" }.joined(separator: "\n") ?? "Test failed"

              if let testCase = payload._testCase {
                // Parameterized test case failure
                let key = TestCaseKey(testID: testID, caseID: testCase.id)
                if var result = testCaseResults[key] {
                  result.passed = false
                  result.failureMessage = failureMessage
                  testCaseResults[key] = result
                } else {
                  testCaseResults[key] = TestCaseResult(
                    testCase: testCase,
                    duration: 0,
                    passed: false,
                    failureMessage: failureMessage
                  )
                }
              } else {
                // Regular test failure
                if var result = testResults[testID] {
                  result.passed = false
                  // 参数化用例的各个 case 折叠在同一个 testID 下且可能并行交错，
                  // 较早 iteration 的 issue 不覆盖较晚 iteration 的失败信息，
                  // 让失败信息尽量来自最后一次执行。
                  let isOlderIteration =
                    (payload.iteration ?? 0) < (result.failureIteration ?? 0)
                  if !isOlderIteration {
                    result.failureMessage = failureMessage
                    result.failureIteration = payload.iteration
                  }
                  testResults[testID] = result
                } else {
                  testResults[testID] = TestExecutionResult(
                    duration: 0,
                    passed: false,
                    failureMessage: failureMessage,
                    failureIteration: payload.iteration
                  )
                }
              }
            }

          case .testSkipped:
            if let testID = payload.testID {
              testResults[testID] = TestExecutionResult(
                duration: 0,
                passed: true,
                failureMessage: nil,
                skipped: true
              )
            }

          case .runStarted, .runEnded:
            break
          }
        }
      }
    }

    // Build JUnit test suites
    return buildTestSuites(
      definitions: testDefinitions,
      suiteDisplayNames: suiteDisplayNames,
      testResults: testResults,
      testCaseResults: testCaseResults
    )
  }

  /// Builds JUnit test suites from parsed data.
  private func buildTestSuites(
    definitions: [String: TestDefinition],
    suiteDisplayNames: [String: String],
    testResults: [String: TestExecutionResult],
    testCaseResults: [TestCaseKey: TestCaseResult]
  ) -> JUnitTestSuites {
    var suites = JUnitTestSuites()

    // Group test functions by their parent suite
    // Test ID format: "Module.Suite/SubSuite/testFunction()/file.swift:line:col"
    var suiteTests: [String: [(TestDefinition, TestExecutionResult?)]] = [:]

    for (id, definition) in definitions {
      guard definition.kind == .function else { continue }

      // Extract suite path from test ID
      let suitePath = extractSuitePath(from: id)

      if suiteTests[suitePath] == nil {
        suiteTests[suitePath] = []
      }

      let result = testResults[id]
      suiteTests[suitePath]?.append((definition, result))
    }

    // Create JUnit test suites
    for (suitePath, tests) in suiteTests.sorted(by: { $0.key < $1.key }) {
      var suite = JUnitTestSuite(name: suitePath)

      for (definition, result) in tests {
        // Build nested display name with parent suite context
        let nestedName = buildNestedDisplayName(
          testID: definition.id,
          testDisplayName: definition.displayName,
          suiteDisplayNames: suiteDisplayNames
        )

        if definition.isParameterized && !definition.testCases.isEmpty {
          // Create a test case for each parameterized argument
          for testCase in definition.testCases {
            let key = TestCaseKey(testID: definition.id, caseID: testCase.id)
            let caseResult = testCaseResults[key]

            let testCaseName = "\(nestedName) [\(testCase.displayName)]"
            var junitCase = JUnitTestCase(
              classname: suitePath,
              name: testCaseName,
              time: caseResult?.duration ?? 0
            )

            if let caseResult = caseResult, !caseResult.passed {
              junitCase.failure = JUnitFailure(
                message: caseResult.failureMessage ?? "Test failed"
              )
            }

            suite.testCases.append(junitCase)
          }
        } else {
          // Regular test case
          var junitCase = JUnitTestCase(
            classname: suitePath,
            name: nestedName,
            time: result?.duration ?? 0
          )

          if let result = result {
            if result.skipped {
              junitCase.skipped = true
            } else if !result.passed {
              junitCase.failure = JUnitFailure(
                message: result.failureMessage ?? "Test failed"
              )
            }
          }

          suite.testCases.append(junitCase)
        }
      }

      if !suite.testCases.isEmpty {
        suites.suites.append(suite)
      }
    }

    return suites
  }

  /// Extracts the top-level suite path from a test ID.
  /// Example: "LLMClientsTests.CloudClientTests/HeaderBuilding/testFunc()/file.swift:10:5"
  /// Returns: "LLMClientsTests.CloudClientTests" (only the first part, for grouping)
  private func extractSuitePath(from testID: String) -> String {
    // Split by "/" and take only the first part (top-level suite)
    // This keeps all nested tests grouped under one suite
    let parts = testID.split(separator: "/")

    guard let firstPart = parts.first else {
      return "Default"
    }

    return String(firstPart)
  }

  /// Builds a nested display name by combining parent suite displayNames with the test displayName.
  /// Example: For testID "Module.Suite/SubSuite/Context/func()/file:1:1"
  /// Returns: "SubSuite / Context / testDisplayName"
  private func buildNestedDisplayName(
    testID: String,
    testDisplayName: String,
    suiteDisplayNames: [String: String]
  ) -> String {
    // Extract parent suite IDs from testID
    // Example: "A.B/C/D/func()/file:1:1" -> ["A.B", "A.B/C", "A.B/C/D"]
    let parts = testID.split(separator: "/")
    var parentIDs: [String] = []
    var currentPath = ""

    for part in parts {
      let partStr = String(part)
      // Stop at function name or source location
      if partStr.contains(":") || partStr.contains("()") {
        break
      }
      if currentPath.isEmpty {
        currentPath = partStr
      } else {
        currentPath += "/" + partStr
      }
      parentIDs.append(currentPath)
    }

    // Skip the first part (module-level suite like "LLMClientsTests.ChatCompletionsEncodersTests")
    // and get displayNames for nested suites
    let nestedDisplayNames = parentIDs.dropFirst().compactMap { suiteDisplayNames[$0] }

    if nestedDisplayNames.isEmpty {
      return testDisplayName
    }

    return (nestedDisplayNames + [testDisplayName]).joined(separator: " / ")
  }
}

// MARK: - Internal types

private struct TestDefinition {
  let id: String
  let displayName: String
  let name: String
  let kind: TestPayload.TestKind
  let isParameterized: Bool
  let testCases: [TestCase]
  let sourceLocation: SourceLocation?
}

private struct TestCaseKey: Hashable {
  let testID: String
  let caseID: String
}

private struct TestExecutionResult {
  var duration: Double
  var passed: Bool
  var failureMessage: String?
  /// `failureMessage` 来自第几次 iteration；事件流不带 iteration 时为 nil。
  var failureIteration: Int? = nil
  var skipped: Bool = false
}

private struct TestCaseResult {
  let testCase: TestCase
  var duration: Double
  var passed: Bool
  var failureMessage: String?
}
