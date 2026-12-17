//
//  JUnitXMLGenerator.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Generates JUnit XML from test suites.
struct JUnitXMLGenerator: Sendable {
  /// Generates JUnit XML string from test suites.
  func generate(from suites: JUnitTestSuites) -> String {
    var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    xml += "<testsuites tests=\"\(suites.totalTests)\" "
    xml += "failures=\"\(suites.totalFailures)\" "
    xml += "errors=\"0\" "
    xml += "skipped=\"\(suites.totalSkipped)\" "
    xml += "time=\"\(formatTime(suites.totalTime))\">\n"

    for suite in suites.suites {
      xml += generateSuite(suite)
    }

    xml += "</testsuites>\n"
    return xml
  }

  /// Generates XML for a single test suite.
  private func generateSuite(_ suite: JUnitTestSuite) -> String {
    var xml = "  <testsuite name=\"\(escapeXML(suite.name))\" "
    xml += "tests=\"\(suite.tests)\" "
    xml += "failures=\"\(suite.failures)\" "
    xml += "errors=\"0\" "
    xml += "skipped=\"\(suite.skipped)\" "
    xml += "time=\"\(formatTime(suite.time))\">\n"

    for testCase in suite.testCases {
      xml += generateTestCase(testCase)
    }

    xml += "  </testsuite>\n"
    return xml
  }

  /// Generates XML for a single test case.
  private func generateTestCase(_ testCase: JUnitTestCase) -> String {
    var xml = "    <testcase classname=\"\(escapeXML(testCase.classname))\" "
    xml += "name=\"\(escapeXML(testCase.name))\" "
    xml += "time=\"\(formatTime(testCase.time))\""

    if testCase.failure != nil || testCase.skipped {
      xml += ">\n"

      if let failure = testCase.failure {
        xml += "      <failure message=\"\(escapeXML(failure.message))\" "
        xml += "type=\"\(escapeXML(failure.type))\">"
        xml += escapeXML(failure.details ?? failure.message)
        xml += "</failure>\n"
      }

      if testCase.skipped {
        xml += "      <skipped />\n"
      }

      xml += "    </testcase>\n"
    } else {
      xml += " />\n"
    }

    return xml
  }

  /// Escapes special XML characters.
  private func escapeXML(_ string: String) -> String {
    var result = string
    result = result.replacingOccurrences(of: "&", with: "&amp;")
    result = result.replacingOccurrences(of: "<", with: "&lt;")
    result = result.replacingOccurrences(of: ">", with: "&gt;")
    result = result.replacingOccurrences(of: "\"", with: "&quot;")
    result = result.replacingOccurrences(of: "'", with: "&apos;")
    return result
  }

  /// Formats time as a string with appropriate precision.
  private func formatTime(_ seconds: Double) -> String {
    String(format: "%.6f", seconds)
  }
}
