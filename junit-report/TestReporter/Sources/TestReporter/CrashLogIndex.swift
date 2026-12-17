//
//  CrashLogIndex.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Crash logs exported from a result bundle, looked up by the test they are attached to.
///
/// Built from the directory written by
/// `xcrun xcresulttool export attachments --only-failures --filter '*.ips'`:
/// the `.ips` files plus a `manifest.json` that says which test each file belongs to.
///
/// Loading is best effort. Crash logs only add detail to a report, so a missing
/// manifest or an unreadable file is collected in `warnings` and otherwise ignored;
/// the report is still written without that detail.
struct CrashLogIndex: Sendable {
  /// The index of a result bundle without crash logs.
  static let empty = CrashLogIndex()

  /// Keyed by test identifier URL, which includes the test bundle and is unique.
  private var crashLogsByURL: [String: [CrashLog]] = [:]
  /// Keyed by the short identifier, for manifest entries that carry no URL.
  private var crashLogsByIdentifier: [String: [CrashLog]] = [:]

  /// What could not be read, for the caller to print.
  private(set) var warnings: [String] = []

  private init() {}

  /// Reads `manifest.json` and the crash logs it lists from `attachmentsDirectory`.
  init(attachmentsDirectory: URL) {
    let manifestURL = attachmentsDirectory.appendingPathComponent("manifest.json")
    let entries: [ManifestEntry]
    do {
      entries = try JSONDecoder().decode([ManifestEntry].self, from: Data(contentsOf: manifestURL))
    } catch {
      warnings.append("Cannot read \(manifestURL.path): \(error.localizedDescription)")
      return
    }

    for entry in entries {
      let crashLogs = (entry.attachments ?? []).compactMap { attachment -> CrashLog? in
        guard let fileName = attachment.exportedFileName,
              fileName.lowercased().hasSuffix(".ips") else {
          return nil
        }
        do {
          let fileURL = attachmentsDirectory.appendingPathComponent(fileName)
          return try CrashLog(ipsData: Data(contentsOf: fileURL))
        } catch {
          warnings.append("Cannot read crash log \(fileName): \(error.localizedDescription)")
          return nil
        }
      }
      guard !crashLogs.isEmpty else {
        continue
      }

      if let url = entry.testIdentifierURL {
        crashLogsByURL[url, default: []] += crashLogs
      } else if let identifier = entry.testIdentifier {
        crashLogsByIdentifier[identifier, default: []] += crashLogs
      }
    }
  }

  /// The crash logs attached to a test case.
  func crashLogs(for node: TestNode) -> [CrashLog] {
    if let url = node.nodeIdentifierURL, let crashLogs = crashLogsByURL[url] {
      return crashLogs
    }
    if let identifier = node.nodeIdentifier, let crashLogs = crashLogsByIdentifier[identifier] {
      return crashLogs
    }
    return []
  }

  /// One test's entry in `manifest.json`, limited to the fields this reporter reads.
  private struct ManifestEntry: Decodable {
    let testIdentifier: String?
    let testIdentifierURL: String?
    let attachments: [Attachment]?

    struct Attachment: Decodable {
      let exportedFileName: String?
    }
  }
}
