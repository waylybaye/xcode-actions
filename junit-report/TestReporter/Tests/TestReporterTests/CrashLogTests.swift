//
//  CrashLogTests.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation
import Testing

@testable import TestReporter

/// A hand-written `.ips` crash report: the metadata line, then the report document.
///
/// The stack mirrors a SwiftUI view reading a missing environment object: two runtime
/// frames, then the view's own code with a source location.
private let sampleIPS = """
  {"app_name":"SampleApp","bug_type":"309","name":"SampleApp"}
  {
    "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP"},
    "faultingThread": 1,
    "threads": [
      {"frames": [{"imageIndex": 2, "symbol": "mach_msg_trap"}]},
      {
        "triggered": true,
        "frames": [
          {"imageIndex": 0, "symbol": "_assertionFailure(_:_:file:line:flags:)"},
          {"imageIndex": 0, "symbol": "EnvironmentObject.wrappedValue.getter"},
          {"imageIndex": 1, "symbol": "Sidebar.body.getter", "sourceFile": "Sidebar.swift", "sourceLine": 42},
          {"imageIndex": 1, "symbol": "thunk for Sidebar.body", "sourceFile": "<compiler-generated>", "sourceLine": 0},
          {"imageIndex": 9}
        ]
      }
    ],
    "usedImages": [
      {"name": "libswiftCore.dylib"},
      {"name": "SampleApp.debug.dylib"},
      {"name": "libsystem_kernel.dylib"}
    ]
  }
  """

private func decodeCrashLog(_ ips: String) throws -> CrashLog {
  try CrashLog(ipsData: Data(ips.utf8))
}

@Suite("CrashLog")
struct CrashLogTests {

  @Suite("Given an .ips crash report")
  struct IPSReport {
    @Test("it should read the exception and the crashed thread's stack")
    func decodeCrashedThread() throws {
      let crashLog = try decodeCrashLog(sampleIPS)

      let expected = CrashLog(
        exceptionType: "EXC_BREAKPOINT",
        signal: "SIGTRAP",
        messages: [],
        crashedThreadFrames: [
          .init(
            imageName: "libswiftCore.dylib", symbol: "_assertionFailure(_:_:file:line:flags:)",
            sourceFile: nil, sourceLine: nil),
          .init(
            imageName: "libswiftCore.dylib", symbol: "EnvironmentObject.wrappedValue.getter",
            sourceFile: nil, sourceLine: nil),
          .init(
            imageName: "SampleApp.debug.dylib", symbol: "Sidebar.body.getter",
            sourceFile: "Sidebar.swift", sourceLine: 42),
          .init(
            imageName: "SampleApp.debug.dylib", symbol: "thunk for Sidebar.body",
            sourceFile: "<compiler-generated>", sourceLine: 0),
          // An image index past the image list leaves the frame without an image name
          .init(imageName: nil, symbol: nil, sourceFile: nil, sourceLine: nil),
        ]
      )
      #expect(crashLog == expected, "should decode the thread marked as triggered, frame by frame")
    }

    @Test("it should fall back to faultingThread when no thread is marked as triggered")
    func decodeFaultingThread() throws {
      let ips = sampleIPS.replacingOccurrences(of: "\"triggered\": true,", with: "")
      let crashLog = try decodeCrashLog(ips)

      #expect(
        crashLog.crashedThreadFrames.first?.symbol == "_assertionFailure(_:_:file:line:flags:)",
        "should take the thread at index faultingThread (1), not the first thread"
      )
    }

    @Test("it should collect application specific information, ordered by library name")
    func decodeMessages() throws {
      let ips = sampleIPS.replacingOccurrences(
        of: "\"faultingThread\": 1,",
        with: """
          "faultingThread": 1,
          "asi": {"libswiftCore.dylib": ["Fatal error: boom"], "libsystem_c.dylib": ["abort() called"]},
          """
      )
      let crashLog = try decodeCrashLog(ips)

      #expect(
        crashLog.messages == ["Fatal error: boom", "abort() called"],
        "should flatten the messages of every library in a stable order"
      )
    }

    @Test("it should treat line 0 as no source location")
    func sourceLocation() throws {
      let frames = try decodeCrashLog(sampleIPS).crashedThreadFrames

      #expect(
        frames.map(\.sourceLocation) == [nil, nil, "Sidebar.swift:42", nil, nil],
        "only the frame with a real file and line should have a location"
      )
    }
  }

  @Suite("Given a report in an unexpected shape")
  struct UnexpectedShape {
    @Test("it should decode the fields that still parse")
    func decodePartialReport() throws {
      // `threads` is not an array here; the exception is still readable
      let ips = """
        {"name":"SampleApp"}
        {"exception": {"type": "EXC_CRASH"}, "threads": "none"}
        """
      let crashLog = try decodeCrashLog(ips)

      let expected = CrashLog(exceptionType: "EXC_CRASH", signal: nil, messages: [], crashedThreadFrames: [])
      #expect(crashLog == expected, "should keep the exception and drop the unreadable threads")
    }

    @Test(
      "it should reject data that is not an .ips report",
      arguments: [
        "a single line without a report",
        "{\"name\":\"SampleApp\"}\nnot json",
      ]
    )
    func rejectInvalidData(ips: String) {
      #expect(throws: ReporterError.self, "should throw instead of returning an empty crash log") {
        try decodeCrashLog(ips)
      }
    }
  }
}

@Suite("CrashLogFormatter")
struct CrashLogFormatterTests {
  let formatter = CrashLogFormatter()

  @Test("it should name the exception and the first frame with a source location in the headline")
  func headlineWithSourceLocation() throws {
    let headline = formatter.headline(for: try decodeCrashLog(sampleIPS))

    #expect(
      headline == "EXC_BREAKPOINT (SIGTRAP) in Sidebar.body.getter (Sidebar.swift:42)",
      "should skip the runtime frames above the first frame that has a file and line"
    )
  }

  @Test("it should put application specific information in the headline on one line")
  func headlineWithMessages() {
    let crashLog = CrashLog(
      exceptionType: "EXC_CRASH",
      signal: "SIGABRT",
      messages: ["Fatal error: boom\nwhile testing", "abort() called"],
      crashedThreadFrames: [.init(imageName: "libsystem_c.dylib", symbol: "abort", sourceFile: nil, sourceLine: nil)]
    )

    #expect(
      formatter.headline(for: crashLog) == "EXC_CRASH (SIGABRT): Fatal error: boom while testing abort() called",
      "should join the messages on one line and name no frame when none has a source location"
    )
  }

  @Test("it should return no headline for an empty crash log")
  func headlineOfEmptyCrashLog() {
    let crashLog = CrashLog(exceptionType: nil, signal: nil, messages: [], crashedThreadFrames: [])

    #expect(formatter.headline(for: crashLog) == nil, "an empty crash log has nothing to say")
  }

  @Test("it should list the crashed thread's frames in the details and count the ones it cuts")
  func detailsWithFrameLimit() throws {
    var formatter = CrashLogFormatter()
    formatter.frameLimit = 3

    let details = formatter.details(for: try decodeCrashLog(sampleIPS))

    let expected = """
      Crash log: EXC_BREAKPOINT (SIGTRAP)
      Crashed thread:
        0  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:)
        1  libswiftCore.dylib  EnvironmentObject.wrappedValue.getter
        2  SampleApp.debug.dylib  Sidebar.body.getter (Sidebar.swift:42)
        … 2 more frames
      """
    #expect(details == expected, "should print frameLimit frames, then how many were left out")
  }

  @Test("it should mark frames without an image or a symbol in the details")
  func detailsOfUnsymbolicatedFrames() {
    let crashLog = CrashLog(
      exceptionType: nil,
      signal: "SIGSEGV",
      messages: ["Fatal error: boom"],
      crashedThreadFrames: [.init(imageName: nil, symbol: nil, sourceFile: nil, sourceLine: nil)]
    )

    let expected = """
      Crash log: SIGSEGV
      Fatal error: boom
      Crashed thread:
        0  ???  ???
      """
    #expect(formatter.details(for: crashLog) == expected, "should keep the frame and show ??? for what is missing")
  }
}

@Suite("CrashLogIndex")
struct CrashLogIndexTests {
  /// Writes an attachments directory the way `xcresulttool export attachments` does.
  private func makeAttachmentsDirectory(manifest: String?, files: [String: String]) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("CrashLogIndexTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if let manifest {
      try Data(manifest.utf8).write(to: directory.appendingPathComponent("manifest.json"))
    }
    for (name, content) in files {
      try Data(content.utf8).write(to: directory.appendingPathComponent(name))
    }
    return directory
  }

  private func testCase(identifier: String, url: String?) -> TestNode {
    TestNode(
      name: "testExample()", nodeType: .testCase, result: .failed, children: nil,
      nodeIdentifier: identifier, nodeIdentifierURL: url, duration: nil, durationInSeconds: nil)
  }

  private let manifest = """
    [
      {
        "testIdentifier": "SampleTests/testExample()",
        "testIdentifierURL": "test://com.apple.xcode/Sample/AppTests/SampleTests/testExample",
        "attachments": [
          {"exportedFileName": "A.ips", "suggestedHumanReadableName": "Crash Log.ips"},
          {"exportedFileName": "B.png"}
        ]
      },
      {
        "testIdentifier": "LegacyTests/testOld()",
        "attachments": [{"exportedFileName": "C.ips"}]
      }
    ]
    """

  @Test("it should find a test's crash logs by its identifier URL")
  func lookUpByURL() throws {
    let directory = try makeAttachmentsDirectory(manifest: manifest, files: ["A.ips": sampleIPS, "C.ips": sampleIPS])
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = CrashLogIndex(attachmentsDirectory: directory)

    let crashed = testCase(
      identifier: "SampleTests/testExample()",
      url: "test://com.apple.xcode/Sample/AppTests/SampleTests/testExample")
    // Same short identifier in another test bundle: a different test
    let namesake = testCase(
      identifier: "SampleTests/testExample()",
      url: "test://com.apple.xcode/Sample/OtherTests/SampleTests/testExample")

    #expect(index.warnings.isEmpty, "a complete directory should load without warnings")
    #expect(index.crashLogs(for: crashed).count == 1, "should load the .ips attachment and skip the .png")
    #expect(index.crashLogs(for: namesake).isEmpty, "a test in another bundle should not inherit the crash log")
  }

  @Test("it should fall back to the short identifier for manifest entries without a URL")
  func lookUpByIdentifier() throws {
    let directory = try makeAttachmentsDirectory(manifest: manifest, files: ["A.ips": sampleIPS, "C.ips": sampleIPS])
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = CrashLogIndex(attachmentsDirectory: directory)

    let legacy = testCase(identifier: "LegacyTests/testOld()", url: nil)

    #expect(index.crashLogs(for: legacy).count == 1, "should match by identifier when the manifest has no URL")
  }

  @Test("it should warn and stay empty when the manifest is missing")
  func missingManifest() throws {
    let directory = try makeAttachmentsDirectory(manifest: nil, files: [:])
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = CrashLogIndex(attachmentsDirectory: directory)

    let crashed = testCase(
      identifier: "SampleTests/testExample()",
      url: "test://com.apple.xcode/Sample/AppTests/SampleTests/testExample")

    #expect(index.warnings.count == 1, "should report the unreadable manifest once")
    #expect(index.crashLogs(for: crashed).isEmpty, "should offer no crash logs")
  }

  @Test("it should warn about an unreadable crash log and keep the others")
  func unreadableCrashLog() throws {
    let directory = try makeAttachmentsDirectory(manifest: manifest, files: ["A.ips": "not a crash log", "C.ips": sampleIPS])
    defer { try? FileManager.default.removeItem(at: directory) }
    let index = CrashLogIndex(attachmentsDirectory: directory)

    let legacy = testCase(identifier: "LegacyTests/testOld()", url: nil)

    #expect(index.warnings.count == 1, "should report the one file that failed to parse")
    #expect(index.crashLogs(for: legacy).count == 1, "the readable crash log should still load")
  }
}

@Suite("TestNodeParser with crash logs")
struct TestNodeParserCrashLogTests {
  /// A test bundle with one test that crashed its host process and one ordinary failure.
  private let resultJSON = """
    {
      "testNodes": [
        {
          "name": "AppTests",
          "nodeType": "Unit test bundle",
          "result": "Failed",
          "children": [
            {
              "name": "SampleTests",
              "nodeType": "Test Suite",
              "result": "Failed",
              "children": [
                {
                  "name": "testCrash()",
                  "nodeType": "Test Case",
                  "result": "Failed",
                  "nodeIdentifier": "SampleTests/testCrash()",
                  "nodeIdentifierURL": "test://com.apple.xcode/Sample/AppTests/SampleTests/testCrash",
                  "children": [{"name": "Crash: SampleApp", "nodeType": "Failure Message"}]
                },
                {
                  "name": "testAssertion()",
                  "nodeType": "Test Case",
                  "result": "Failed",
                  "nodeIdentifier": "SampleTests/testAssertion()",
                  "nodeIdentifierURL": "test://com.apple.xcode/Sample/AppTests/SampleTests/testAssertion",
                  "children": [{"name": "XCTAssertEqual failed", "nodeType": "Failure Message"}]
                }
              ]
            }
          ]
        }
      ]
    }
    """

  private let manifest = """
    [
      {
        "testIdentifier": "SampleTests/testCrash()",
        "testIdentifierURL": "test://com.apple.xcode/Sample/AppTests/SampleTests/testCrash",
        "attachments": [{"exportedFileName": "A.ips"}]
      }
    ]
    """

  private func generateXML(crashLogs: CrashLogIndex) throws -> String {
    let result = try JSONDecoder().decode(XcodeTestResult.self, from: Data(resultJSON.utf8))
    var parser = TestNodeParser()
    parser.crashLogs = crashLogs
    return JUnitXMLGenerator().generate(from: parser.parse(result))
  }

  /// The report as it was before crash logs were supported.
  private let baselineXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <testsuites tests="2" failures="2" errors="0" skipped="0" time="0.000000">
      <testsuite name="AppTests.SampleTests" tests="2" failures="2" errors="0" skipped="0" time="0.000000">
        <testcase classname="AppTests.SampleTests" name="testCrash()" time="0.000000">
          <failure message="Crash: SampleApp" type="Failure">Crash: SampleApp</failure>
        </testcase>
        <testcase classname="AppTests.SampleTests" name="testAssertion()" time="0.000000">
          <failure message="XCTAssertEqual failed" type="Failure">XCTAssertEqual failed</failure>
        </testcase>
      </testsuite>
    </testsuites>

    """

  @Test("it should leave the report unchanged when there are no crash logs")
  func reportWithoutCrashLogs() throws {
    let xml = try generateXML(crashLogs: .empty)

    #expect(xml == baselineXML, "a report without crash logs should match the baseline byte for byte")
  }

  @Test("it should add the crash log to the crashed test only")
  func reportWithCrashLog() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("TestNodeParserCrashLogTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(manifest.utf8).write(to: directory.appendingPathComponent("manifest.json"))
    try Data(sampleIPS.utf8).write(to: directory.appendingPathComponent("A.ips"))

    let xml = try generateXML(crashLogs: CrashLogIndex(attachmentsDirectory: directory))

    let expected = """
      <?xml version="1.0" encoding="UTF-8"?>
      <testsuites tests="2" failures="2" errors="0" skipped="0" time="0.000000">
        <testsuite name="AppTests.SampleTests" tests="2" failures="2" errors="0" skipped="0" time="0.000000">
          <testcase classname="AppTests.SampleTests" name="testCrash()" time="0.000000">
            <failure message="Crash: SampleApp
      EXC_BREAKPOINT (SIGTRAP) in Sidebar.body.getter (Sidebar.swift:42)" type="Failure">Crash: SampleApp
      EXC_BREAKPOINT (SIGTRAP) in Sidebar.body.getter (Sidebar.swift:42)

      Crash log: EXC_BREAKPOINT (SIGTRAP)
      Crashed thread:
        0  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:)
        1  libswiftCore.dylib  EnvironmentObject.wrappedValue.getter
        2  SampleApp.debug.dylib  Sidebar.body.getter (Sidebar.swift:42)
        3  SampleApp.debug.dylib  thunk for Sidebar.body
        4  ???  ???</failure>
          </testcase>
          <testcase classname="AppTests.SampleTests" name="testAssertion()" time="0.000000">
            <failure message="XCTAssertEqual failed" type="Failure">XCTAssertEqual failed</failure>
          </testcase>
        </testsuite>
      </testsuites>

      """
    #expect(xml == expected, "the crashed test should carry the headline and the stack, the other failure nothing new")
  }
}
