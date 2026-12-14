//
//  TestReporter.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import ArgumentParser
import Foundation

/// Converts Xcode test result JSON to JUnit XML format.
@main
struct TestReporter: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "test-reporter",
    abstract: "Converts Xcode test result JSON to JUnit XML format",
    discussion: """
      Reads JSON output from 'xcrun xcresulttool get test-results tests' and converts it to JUnit XML.
      Also supports Swift Testing JSON event stream format.

      Examples:
        # Convert xcresulttool output
        test-reporter --input test-results.json --output junit.xml

        # Read from stdin, write to stdout
        xcresulttool get test-results tests --path test.xcresult | test-reporter

        # Convert Swift Testing JSON events
        swift test --experimental-event-stream-output > events.json 2>&1
        test-reporter --input-json events.json --output junit.xml

        # Multiple Swift Testing event files
        test-reporter --input-json events1.json events2.json --output junit.xml
      """
  )

  @Option(name: [.short, .long], help: "Input JSON file path for xcresulttool format (use '-' for stdin)")
  var input: String = "-"

  @Option(
    name: [.customLong("input-json")],
    parsing: .upToNextOption,
    help: "Input JSON event files (Swift Testing format)"
  )
  var inputJSON: [String] = []

  @Option(name: [.short, .long], help: "Output XML file path (use '-' for stdout)")
  var output: String = "-"

  mutating func run() throws {
    let suites: JUnitTestSuites

    if !inputJSON.isEmpty {
      // Use Swift Testing JSON event parser
      suites = try parseSwiftTestingEvents()
    } else {
      // Use xcresulttool parser
      suites = try parseXcresulttool()
    }

    let generator = JUnitXMLGenerator()
    let xml = generator.generate(from: suites)

    // Write output
    if output == "-" {
      print(xml, terminator: "")
    } else {
      let url = URL(fileURLWithPath: output)
      do {
        try xml.write(to: url, atomically: true, encoding: .utf8)
      } catch {
        throw ReporterError.writeError(error.localizedDescription)
      }
    }
  }

  /// Parses Swift Testing JSON event files.
  private func parseSwiftTestingEvents() throws -> JUnitTestSuites {
    let parser = SwiftTestingEventParser()
    let urls = inputJSON.map { URL(fileURLWithPath: $0) }

    // Verify files exist
    for (path, url) in zip(inputJSON, urls) {
      guard FileManager.default.fileExists(atPath: url.path) else {
        throw ReporterError.fileNotFound(path)
      }
    }

    return try parser.parse(files: urls)
  }

  /// Parses xcresulttool JSON format.
  private func parseXcresulttool() throws -> JUnitTestSuites {
    // Read input
    let jsonData: Data
    if input == "-" {
      jsonData = FileHandle.standardInput.readDataToEndOfFile()
    } else {
      let url = URL(fileURLWithPath: input)
      guard FileManager.default.fileExists(atPath: input) else {
        throw ReporterError.fileNotFound(input)
      }
      jsonData = try Data(contentsOf: url)
    }

    // Parse JSON
    let decoder = JSONDecoder()
    let testResult: XcodeTestResult
    do {
      testResult = try decoder.decode(XcodeTestResult.self, from: jsonData)
    } catch {
      throw ReporterError.invalidJSON(error.localizedDescription)
    }

    // Convert to JUnit
    let parser = TestNodeParser()
    return parser.parse(testResult)
  }
}
