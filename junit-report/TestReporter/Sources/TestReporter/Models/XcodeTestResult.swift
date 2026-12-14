//
//  XcodeTestResult.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Root structure of Xcode test result JSON.
struct XcodeTestResult: Codable, Sendable {
  let devices: [Device]?
  let testNodes: [TestNode]
  let testPlanConfigurations: [TestPlanConfiguration]?

  struct Device: Codable, Sendable {
    let architecture: String?
    let deviceId: String?
    let deviceName: String?
    let modelName: String?
    let osBuildNumber: String?
    let osVersion: String?
    let platform: String?
  }

  struct TestPlanConfiguration: Codable, Sendable {
    let configurationId: String?
    let configurationName: String?
  }
}

/// A node in the test hierarchy.
struct TestNode: Codable, Sendable {
  let name: String
  let nodeType: NodeType
  let result: TestResult?
  let children: [TestNode]?
  let nodeIdentifier: String?
  let nodeIdentifierURL: String?
  let duration: String?
  let durationInSeconds: Double?

  /// Node types listed by `xcrun xcresulttool get test-results tests --schema`
  /// (schema 0.5.0, Xcode 27).
  ///
  /// Decoding never fails on a type missing from this list: Xcode adds types over
  /// time (`Runtime Warning` once broke the whole report), so anything unrecognized
  /// decodes as `.unknown` and the rest of the document is still converted.
  enum NodeType: String, Codable, Sendable {
    case testPlan = "Test Plan"
    case unitTestBundle = "Unit test bundle"
    case uiTestBundle = "UI test bundle"
    case testSuite = "Test Suite"
    case testCase = "Test Case"
    case device = "Device"
    case testPlanConfiguration = "Test Plan Configuration"
    case arguments = "Arguments"
    case repetition = "Repetition"
    case testCaseRun = "Test Case Run"
    case failureMessage = "Failure Message"
    case sourceCodeReference = "Source Code Reference"
    case attachment = "Attachment"
    case expression = "Expression"
    case testValue = "Test Value"
    case runtimeWarning = "Runtime Warning"
    case skipMessage = "Skip Message"
    case expectedFailure = "Expected Failure"
    /// A node type this reporter doesn't know yet.
    case unknown

    init(from decoder: Decoder) throws {
      let rawValue = try decoder.singleValueContainer().decode(String.self)
      self = NodeType(rawValue: rawValue) ?? .unknown
    }
  }

  /// Test results listed by the schema. `unknown` is one of the documented
  /// values; results added by later Xcode versions decode as `.unknown` too.
  enum TestResult: String, Codable, Sendable {
    case passed = "Passed"
    case failed = "Failed"
    case skipped = "Skipped"
    case expectedFailure = "Expected Failure"
    case unknown

    init(from decoder: Decoder) throws {
      let rawValue = try decoder.singleValueContainer().decode(String.self)
      self = TestResult(rawValue: rawValue) ?? .unknown
    }
  }
}
