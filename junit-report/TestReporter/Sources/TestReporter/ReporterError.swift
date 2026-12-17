//
//  ReporterError.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Errors that can occur during test result conversion.
enum ReporterError: Error, LocalizedError {
  case fileNotFound(String)
  case invalidJSON(String)
  case writeError(String)
  case invalidCrashLog(String)

  var errorDescription: String? {
    switch self {
    case .fileNotFound(let path):
      return "File not found: \(path)"
    case .invalidJSON(let message):
      return "Invalid JSON: \(message)"
    case .writeError(let message):
      return "Write error: \(message)"
    case .invalidCrashLog(let message):
      return "Invalid crash log: \(message)"
    }
  }
}
