//
//  JUnitTestResult.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// JUnit XML testsuites element.
struct JUnitTestSuites: Sendable {
  var suites: [JUnitTestSuite] = []

  var totalTests: Int {
    suites.reduce(0) { $0 + $1.testCases.count }
  }

  var totalFailures: Int {
    suites.reduce(0) { $0 + $1.failures }
  }

  var totalSkipped: Int {
    suites.reduce(0) { $0 + $1.skipped }
  }

  var totalTime: Double {
    suites.reduce(0) { $0 + $1.time }
  }
}

/// JUnit XML testsuite element.
struct JUnitTestSuite: Sendable {
  let name: String
  var testCases: [JUnitTestCase] = []

  var tests: Int { testCases.count }
  var failures: Int { testCases.filter { $0.failure != nil }.count }
  var skipped: Int { testCases.filter { $0.skipped }.count }
  var time: Double { testCases.reduce(0) { $0 + $1.time } }
}

/// JUnit XML testcase element.
struct JUnitTestCase: Sendable {
  let classname: String
  let name: String
  let time: Double
  var failure: JUnitFailure?
  var skipped: Bool = false
}

/// JUnit XML failure element.
struct JUnitFailure: Sendable {
  /// The `message` attribute: a short description, shown wherever space is tight.
  let message: String
  let type: String
  /// The element's text: the full account, such as a crash stack.
  /// `nil` repeats `message`, which is all most failures have.
  let details: String?

  init(message: String, type: String = "Failure", details: String? = nil) {
    self.message = message
    self.type = type
    self.details = details
  }
}
