//
//  CrashLogFormatter.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// Renders a crash log as the text a JUnit failure carries.
struct CrashLogFormatter: Sendable {
  /// How many frames of the crashed thread to print.
  ///
  /// The frames that explain a crash sit near the top, but not always at the very top:
  /// an abort raised inside the runtime puts a dozen system frames above the caller.
  /// A full stack would bury the report, so the rest is cut and counted.
  var frameLimit = 25

  /// One line that says what happened and where, for the failure message.
  ///
  /// Example: `EXC_BREAKPOINT (SIGTRAP) in Sidebar.body.getter (Sidebar.swift:42)`
  /// - Returns: `nil` when the crash log carries no exception, no message and no
  ///   frame with a source location.
  func headline(for crashLog: CrashLog) -> String? {
    var headline = [exceptionDescription(of: crashLog), singleLine(crashLog.messages)]
      .compactMap { $0 }
      .joined(separator: ": ")

    if let frame = blamedFrame(of: crashLog), let description = describe(frame) {
      headline += headline.isEmpty ? "Crashed in \(description)" : " in \(description)"
    }
    return headline.isEmpty ? nil : headline
  }

  /// The exception, the messages left by the crashing libraries and the top of the
  /// crashed thread's stack, for the failure body.
  func details(for crashLog: CrashLog) -> String {
    var lines = ["Crash log: \(exceptionDescription(of: crashLog) ?? "unknown exception")"]
    lines += crashLog.messages

    let frames = crashLog.crashedThreadFrames
    if !frames.isEmpty {
      lines.append("Crashed thread:")
      for (index, frame) in frames.prefix(frameLimit).enumerated() {
        let imageName = frame.imageName ?? "???"
        lines.append("  \(index)  \(imageName)  \(describe(frame) ?? "???")")
      }
      if frames.count > frameLimit {
        lines.append("  … \(frames.count - frameLimit) more frames")
      }
    }
    return lines.joined(separator: "\n")
  }

  /// `EXC_BREAKPOINT (SIGTRAP)`, or whichever half the crash log has.
  private func exceptionDescription(of crashLog: CrashLog) -> String? {
    switch (crashLog.exceptionType, crashLog.signal) {
    case (let type?, let signal?):
      return "\(type) (\(signal))"
    case (let type?, nil):
      return type
    case (nil, let signal?):
      return signal
    case (nil, nil):
      return nil
    }
  }

  /// The frame to name in the headline: the first one with a source location.
  ///
  /// The innermost frames are usually the runtime functions that raised the trap or
  /// called `abort`, which say little. A source location means the frame's binary was
  /// built with debug information, in practice the code under test. A stack without any
  /// such frame names nothing in the headline; picking a frame by position would point
  /// at `abort` or `__pthread_kill`. The stack in the details is there to be read instead.
  private func blamedFrame(of crashLog: CrashLog) -> CrashLog.Frame? {
    crashLog.crashedThreadFrames.first { $0.sourceLocation != nil }
  }

  /// `symbol (File.swift:12)`, with whichever part the frame has.
  private func describe(_ frame: CrashLog.Frame) -> String? {
    switch (frame.symbol, frame.sourceLocation) {
    case (let symbol?, let location?):
      return "\(symbol) (\(location))"
    case (let symbol?, nil):
      return symbol
    case (nil, let location?):
      return location
    case (nil, nil):
      return nil
    }
  }

  /// Joins messages into one line. A message may span several lines itself.
  private func singleLine(_ messages: [String]) -> String? {
    let words = messages.flatMap { $0.split(whereSeparator: \.isWhitespace) }
    return words.isEmpty ? nil : words.joined(separator: " ")
  }
}
