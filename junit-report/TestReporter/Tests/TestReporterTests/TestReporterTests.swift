//
//  TestReporterTests.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation
import Testing

@testable import TestReporter

@Suite("TestNodeParser")
struct TestNodeParserTests {

  @Suite("Given simple test structure")
  struct SimpleTestStructure {
    let sampleJSON = """
      {
        "testNodes": [
          {
            "name": "TestPlan",
            "nodeType": "Test Plan",
            "result": "Passed",
            "children": [
              {
                "name": "MyTests",
                "nodeType": "Unit test bundle",
                "result": "Passed",
                "children": [
                  {
                    "name": "SampleTests",
                    "nodeType": "Test Suite",
                    "result": "Passed",
                    "children": [
                      {
                        "name": "testExample",
                        "nodeType": "Test Case",
                        "result": "Passed",
                        "nodeIdentifier": "SampleTests/testExample()",
                        "durationInSeconds": 0.001
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }
      """

    @Test("it should parse passed test case correctly")
    func parsePassedTestCase() throws {
      let data = sampleJSON.data(using: .utf8)!
      let result = try JSONDecoder().decode(XcodeTestResult.self, from: data)
      let parser = TestNodeParser()
      let suites = parser.parse(result)

      #expect(suites.totalTests == 1, "should have 1 test")
      #expect(suites.totalFailures == 0, "should have 0 failures")
      #expect(suites.suites.count == 1, "should have 1 suite")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.classname == "MyTests.SampleTests", "classname should include bundle and suite")
      #expect(testCase.name == "testExample", "name should match")
      #expect(testCase.failure == nil, "should have no failure")
    }
  }

  @Suite("Given failed test")
  struct FailedTestStructure {
    let failedJSON = """
      {
        "testNodes": [
          {
            "name": "TestPlan",
            "nodeType": "Test Plan",
            "result": "Failed",
            "children": [
              {
                "name": "MyTests",
                "nodeType": "Unit test bundle",
                "result": "Failed",
                "children": [
                  {
                    "name": "FailingTests",
                    "nodeType": "Test Suite",
                    "result": "Failed",
                    "children": [
                      {
                        "name": "testFailing",
                        "nodeType": "Test Case",
                        "result": "Failed",
                        "children": [
                          {
                            "name": "FailingTests.swift:10: Expected true but got false",
                            "nodeType": "Failure Message"
                          }
                        ]
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }
      """

    @Test("it should parse failure message correctly")
    func parseFailedTestCase() throws {
      let data = failedJSON.data(using: .utf8)!
      let result = try JSONDecoder().decode(XcodeTestResult.self, from: data)
      let parser = TestNodeParser()
      let suites = parser.parse(result)

      #expect(suites.totalFailures == 1, "should have 1 failure")

      let testCase = suites.suites[0].testCases[0]
      #expect(testCase.failure != nil, "should have failure")
      #expect(
        testCase.failure?.message.contains("Expected true but got false") == true,
        "failure message should contain assertion"
      )
    }
  }

  @Suite("Given parameterized test")
  struct ParameterizedTestStructure {
    let paramJSON = """
      {
        "testNodes": [
          {
            "name": "TestPlan",
            "nodeType": "Test Plan",
            "result": "Passed",
            "children": [
              {
                "name": "MyTests",
                "nodeType": "Unit test bundle",
                "result": "Passed",
                "children": [
                  {
                    "name": "ParamTests",
                    "nodeType": "Test Suite",
                    "result": "Passed",
                    "children": [
                      {
                        "name": "testWithArgs",
                        "nodeType": "Test Case",
                        "result": "Passed",
                        "children": [
                          {
                            "name": "\\"value1\\"",
                            "nodeType": "Arguments",
                            "result": "Passed",
                            "durationInSeconds": 0.001
                          },
                          {
                            "name": "\\"value2\\"",
                            "nodeType": "Arguments",
                            "result": "Passed",
                            "durationInSeconds": 0.002
                          }
                        ]
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }
      """

    @Test("it should create separate test cases for each argument")
    func parseParameterizedTest() throws {
      let data = paramJSON.data(using: .utf8)!
      let result = try JSONDecoder().decode(XcodeTestResult.self, from: data)
      let parser = TestNodeParser()
      let suites = parser.parse(result)

      #expect(suites.totalTests == 2, "should have 2 tests (one per argument)")

      let testCases = suites.suites[0].testCases
      #expect(testCases[0].name.contains("value1"), "first test should include argument value1")
      #expect(testCases[1].name.contains("value2"), "second test should include argument value2")
    }
  }

  @Suite("Given nested test suites")
  struct NestedSuitesStructure {
    let nestedJSON = """
      {
        "testNodes": [
          {
            "name": "TestPlan",
            "nodeType": "Test Plan",
            "result": "Passed",
            "children": [
              {
                "name": "BundleTests",
                "nodeType": "Unit test bundle",
                "result": "Passed",
                "children": [
                  {
                    "name": "Level1",
                    "nodeType": "Test Suite",
                    "result": "Passed",
                    "children": [
                      {
                        "name": "Level2",
                        "nodeType": "Test Suite",
                        "result": "Passed",
                        "children": [
                          {
                            "name": "Level3",
                            "nodeType": "Test Suite",
                            "result": "Passed",
                            "children": [
                              {
                                "name": "deepTest",
                                "nodeType": "Test Case",
                                "result": "Passed",
                                "durationInSeconds": 0.001
                              }
                            ]
                          }
                        ]
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }
      """

    @Test("it should build correct classname path for deeply nested suites")
    func parseNestedSuites() throws {
      let data = nestedJSON.data(using: .utf8)!
      let result = try JSONDecoder().decode(XcodeTestResult.self, from: data)
      let parser = TestNodeParser()
      let suites = parser.parse(result)

      let testCase = suites.suites[0].testCases[0]
      #expect(
        testCase.classname == "BundleTests.Level1.Level2.Level3",
        "classname should include all nested suite levels"
      )
    }
  }

  /// xcresulttool keeps adding node types and results (`Runtime Warning` used to
  /// fail the whole conversion). The parser must decode any value and still
  /// report every test case.
  @Suite("Given node types and results the parser doesn't model")
  struct UnmodeledValuesStructure {
    let json = """
      {
        "testNodes": [
          {
            "name": "TestPlan",
            "nodeType": "Test Plan",
            "result": "Failed",
            "children": [
              {
                "name": "AppTests",
                "nodeType": "Unit test bundle",
                "result": "Failed",
                "children": [
                  {
                    "name": "StoreTests",
                    "nodeType": "Test Suite",
                    "result": "Failed",
                    "children": [
                      {
                        "name": "testWarns()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                        "durationInSeconds": 0.5,
                        "children": [
                          {
                            "name": "Context is not connected to a persistent store coordinator",
                            "nodeType": "Runtime Warning",
                            "sourceLocation": { "filePath": "/src/Store.swift", "lineNumber": 243 }
                          }
                        ]
                      },
                      {
                        "name": "testFails()",
                        "nodeType": "Test Case",
                        "result": "Failed",
                        "durationInSeconds": 0.25,
                        "children": [
                          { "name": "Store.swift:12: Expectation failed", "nodeType": "Failure Message" },
                          { "name": "Diagnostics", "nodeType": "Future Detail Node" }
                        ]
                      },
                      {
                        "name": "testSkipped()",
                        "nodeType": "Test Case",
                        "result": "Skipped",
                        "children": [
                          { "name": "Requires network", "nodeType": "Skip Message" }
                        ]
                      },
                      {
                        "name": "testKnownIssue()",
                        "nodeType": "Test Case",
                        "result": "Expected Failure",
                        "children": [
                          { "name": "Known issue", "nodeType": "Expected Failure" }
                        ]
                      },
                      {
                        "name": "testUnknownResult()",
                        "nodeType": "Test Case",
                        "result": "unknown"
                      },
                      {
                        "name": "testFutureResult()",
                        "nodeType": "Test Case",
                        "result": "Future Result"
                      }
                    ]
                  },
                  {
                    "name": "Grouping",
                    "nodeType": "Future Grouping Node",
                    "children": [
                      {
                        "name": "GroupedTests",
                        "nodeType": "Test Suite",
                        "result": "Passed",
                        "children": [
                          {
                            "name": "testGrouped()",
                            "nodeType": "Test Case",
                            "result": "Passed",
                            "durationInSeconds": 0.125
                          }
                        ]
                      }
                    ]
                  }
                ]
              },
              {
                "name": "AppUITests",
                "nodeType": "UI test bundle",
                "result": "Passed",
                "children": [
                  {
                    "name": "LaunchTests",
                    "nodeType": "Test Suite",
                    "result": "Passed",
                    "children": [
                      {
                        "name": "testLaunch()",
                        "nodeType": "Test Case",
                        "result": "Passed",
                        "durationInSeconds": 2
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }
      """

    /// Every test case is kept: warnings and unknown details are ignored, an
    /// unknown grouping node is walked through without adding to the classname,
    /// and an unknown result is reported without a verdict.
    let expectedXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <testsuites tests="8" failures="1" errors="0" skipped="1" time="2.875000">
        <testsuite name="AppTests.StoreTests" tests="6" failures="1" errors="0" skipped="1" time="0.750000">
          <testcase classname="AppTests.StoreTests" name="testWarns()" time="0.500000" />
          <testcase classname="AppTests.StoreTests" name="testFails()" time="0.250000">
            <failure message="Store.swift:12: Expectation failed" type="Failure">Store.swift:12: Expectation failed</failure>
          </testcase>
          <testcase classname="AppTests.StoreTests" name="testSkipped()" time="0.000000">
            <skipped />
          </testcase>
          <testcase classname="AppTests.StoreTests" name="testKnownIssue()" time="0.000000" />
          <testcase classname="AppTests.StoreTests" name="testUnknownResult()" time="0.000000" />
          <testcase classname="AppTests.StoreTests" name="testFutureResult()" time="0.000000" />
        </testsuite>
        <testsuite name="AppTests.GroupedTests" tests="1" failures="0" errors="0" skipped="0" time="0.125000">
          <testcase classname="AppTests.GroupedTests" name="testGrouped()" time="0.125000" />
        </testsuite>
        <testsuite name="AppUITests.LaunchTests" tests="1" failures="0" errors="0" skipped="0" time="2.000000">
          <testcase classname="AppUITests.LaunchTests" name="testLaunch()" time="2.000000" />
        </testsuite>
      </testsuites>

      """

    @Test("it should convert every test case and ignore what JUnit can't carry")
    func convertUnmodeledValues() throws {
      let result = try JSONDecoder().decode(XcodeTestResult.self, from: Data(json.utf8))
      let xml = JUnitXMLGenerator().generate(from: TestNodeParser().parse(result))

      #expect(xml == expectedXML, "JUnit XML should match the baseline")
    }
  }
}

@Suite("Tolerant enum decoding")
struct TolerantEnumDecodingTests {
  @Test(
    "Known node type strings decode to their case, others to unknown",
    arguments: [
      ("Runtime Warning", TestNode.NodeType.runtimeWarning),
      ("UI test bundle", .uiTestBundle),
      ("Test Case Run", .testCaseRun),
      ("Future Node Type", .unknown),
    ]
  )
  func decodeNodeType(rawValue: String, expected: TestNode.NodeType) throws {
    let decoded = try JSONDecoder().decode(TestNode.NodeType.self, from: Data("\"\(rawValue)\"".utf8))
    #expect(decoded == expected, "\(rawValue) should decode as \(expected)")
  }

  @Test(
    "Known result strings decode to their case, others to unknown",
    arguments: [
      ("Expected Failure", TestNode.TestResult.expectedFailure),
      ("unknown", .unknown),
      ("Future Result", .unknown),
    ]
  )
  func decodeTestResult(rawValue: String, expected: TestNode.TestResult) throws {
    let decoded = try JSONDecoder().decode(TestNode.TestResult.self, from: Data("\"\(rawValue)\"".utf8))
    #expect(decoded == expected, "\(rawValue) should decode as \(expected)")
  }
}

@Suite("JUnitXMLGenerator")
struct JUnitXMLGeneratorTests {

  @Test("it should generate valid XML structure")
  func generateXML() {
    var suite = JUnitTestSuite(name: "TestSuite")
    suite.testCases = [
      JUnitTestCase(classname: "TestSuite", name: "testPass", time: 0.001),
      JUnitTestCase(
        classname: "TestSuite",
        name: "testFail",
        time: 0.002,
        failure: JUnitFailure(message: "Assertion failed")
      ),
    ]

    var suites = JUnitTestSuites()
    suites.suites = [suite]

    let generator = JUnitXMLGenerator()
    let xml = generator.generate(from: suites)

    #expect(xml.contains("<?xml version=\"1.0\""), "should have XML declaration")
    #expect(xml.contains("<testsuites"), "should have testsuites element")
    #expect(xml.contains("<testsuite name=\"TestSuite\""), "should have testsuite element")
    #expect(xml.contains("<testcase"), "should have testcase elements")
    #expect(xml.contains("<failure"), "should have failure element")
  }

  @Test("it should escape XML special characters")
  func escapeSpecialCharacters() {
    var suite = JUnitTestSuite(name: "Test<Suite>")
    suite.testCases = [
      JUnitTestCase(
        classname: "Test&Class",
        name: "test\"Quote\"",
        time: 0.001,
        failure: JUnitFailure(message: "Error: <value> & 'quote'")
      ),
    ]

    var suites = JUnitTestSuites()
    suites.suites = [suite]

    let generator = JUnitXMLGenerator()
    let xml = generator.generate(from: suites)

    #expect(xml.contains("Test&lt;Suite&gt;"), "should escape < and > in suite name")
    #expect(xml.contains("Test&amp;Class"), "should escape & in classname")
    #expect(xml.contains("test&quot;Quote&quot;"), "should escape quotes in test name")
    #expect(xml.contains("&lt;value&gt;"), "should escape < and > in failure message")
    #expect(xml.contains("&apos;quote&apos;"), "should escape single quotes")
  }
}
