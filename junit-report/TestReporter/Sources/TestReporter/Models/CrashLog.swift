//
//  CrashLog.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

/// The part of an Apple crash report (`.ips`) that explains why a process died.
///
/// Xcode attaches the crash report of the test host to the test that was running when
/// it crashed. The test result itself only says "Crash: <process>", so this is where the
/// reason lives: the exception, and the stack of the thread that crashed.
///
/// Every field is optional. The format is not documented and changes between OS
/// releases, so a missing field leaves a gap in the summary instead of failing the decode.
struct CrashLog: Sendable, Equatable {
  /// Mach exception type, for example `EXC_BREAKPOINT`.
  let exceptionType: String?
  /// POSIX signal, for example `SIGTRAP`.
  let signal: String?
  /// "Application Specific Information": messages the crashing libraries left behind,
  /// such as a Swift `Fatal error: …` line. Often empty for simulator processes.
  let messages: [String]
  /// Stack of the thread that crashed, innermost frame first.
  let crashedThreadFrames: [Frame]

  /// One stack frame.
  struct Frame: Sendable, Equatable {
    /// Name of the binary image the frame belongs to.
    let imageName: String?
    /// Symbol name. `nil` when the frame is not symbolicated.
    let symbol: String?
    /// Source file name. Only present for images with debug information.
    let sourceFile: String?
    let sourceLine: Int?

    /// `File.swift:12` when the frame carries a real source location.
    ///
    /// Compiler-generated code reports line 0, which points nowhere.
    var sourceLocation: String? {
      guard let sourceFile, let sourceLine, sourceLine > 0 else {
        return nil
      }
      return "\(sourceFile):\(sourceLine)"
    }
  }
}

extension CrashLog {
  /// Decodes an `.ips` file.
  ///
  /// An `.ips` file is two JSON documents: a one-line metadata header, then the report.
  /// - Throws: `ReporterError.invalidCrashLog` when the data is not in that shape.
  init(ipsData: Data) throws {
    // The header is a single line, so the report starts after the first line feed.
    guard let headerEnd = ipsData.firstIndex(of: UInt8(ascii: "\n")) else {
      throw ReporterError.invalidCrashLog("missing the metadata header line")
    }
    let body = ipsData[ipsData.index(after: headerEnd)...]

    let report: Report
    do {
      report = try JSONDecoder().decode(Report.self, from: body)
    } catch {
      throw ReporterError.invalidCrashLog(error.localizedDescription)
    }

    let images = report.usedImages ?? []
    let threads = report.threads ?? []
    // `triggered` marks the crashed thread; `faultingThread` is its index and the fallback.
    let crashedThread = threads.first { $0.triggered == true }
      ?? report.faultingThread.flatMap { threads.indices.contains($0) ? threads[$0] : nil }

    self.init(
      exceptionType: report.exception?.type,
      signal: report.exception?.signal,
      // Sorted by library name: dictionary order is not stable between runs.
      messages: (report.asi ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value),
      crashedThreadFrames: (crashedThread?.frames ?? []).map { frame in
        Frame(
          imageName: frame.imageIndex.flatMap { images.indices.contains($0) ? images[$0].name : nil },
          symbol: frame.symbol,
          sourceFile: frame.sourceFile,
          sourceLine: frame.sourceLine
        )
      }
    )
  }

  /// The report document of an `.ips` file, limited to the fields this reporter reads.
  private struct Report: Decodable {
    let exception: Exception?
    let asi: [String: [String]]?
    let faultingThread: Int?
    let threads: [Thread]?
    let usedImages: [Image]?

    struct Exception: Decodable {
      let type: String?
      let signal: String?
    }

    struct Thread: Decodable {
      let triggered: Bool?
      let frames: [Frame]?
    }

    struct Frame: Decodable {
      let imageIndex: Int?
      let symbol: String?
      let sourceFile: String?
      let sourceLine: Int?
    }

    struct Image: Decodable {
      let name: String?
    }

    private enum CodingKeys: String, CodingKey {
      case exception, asi, faultingThread, threads, usedImages
    }

    /// Each field decodes on its own, so one field with an unexpected shape
    /// doesn't cost the fields that still parse.
    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      exception = try? container.decodeIfPresent(Exception.self, forKey: .exception)
      asi = try? container.decodeIfPresent([String: [String]].self, forKey: .asi)
      faultingThread = try? container.decodeIfPresent(Int.self, forKey: .faultingThread)
      threads = try? container.decodeIfPresent([Thread].self, forKey: .threads)
      usedImages = try? container.decodeIfPresent([Image].self, forKey: .usedImages)
    }
  }
}
