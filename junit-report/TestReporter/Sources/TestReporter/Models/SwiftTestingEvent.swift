//
//  SwiftTestingEvent.swift
//  TestReporter
//
//  Created by Baye Wayly
//

import Foundation

// MARK: - Top-level record

/// A single record from Swift Testing JSON event stream.
/// Each line in the output is one of these records.
struct SwiftTestingRecord: Codable, Sendable {
  let kind: RecordKind
  let payload: Payload

  /// ABI 版本。Swift 6.2 及更早输出数字（`0`），6.3 起输出版本串（`"6.3.0"`），
  /// 因此按字符串保存并容忍缺失——该字段本身不参与报告生成，
  /// 类型不匹配不应让整条记录解码失败（否则报告会整份变空）。
  let version: String?

  enum RecordKind: String, Codable, Sendable {
    case test
    case event
  }

  enum CodingKeys: String, CodingKey {
    case kind, payload, version
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    kind = try container.decode(RecordKind.self, forKey: .kind)
    payload = try container.decode(Payload.self, forKey: .payload)

    if let text = try? container.decode(String.self, forKey: .version) {
      version = text
    } else if let number = try? container.decode(Int.self, forKey: .version) {
      version = String(number)
    } else {
      version = nil
    }
  }

  enum Payload: Codable, Sendable {
    case test(TestPayload)
    case event(EventPayload)

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      // Try to decode as test payload first, then event
      if let test = try? container.decode(TestPayload.self),
        test.id != nil
      {
        self = .test(test)
      } else if let event = try? container.decode(EventPayload.self),
        event.kind != nil
      {
        self = .event(event)
      } else {
        throw DecodingError.dataCorruptedError(
          in: container,
          debugDescription: "Cannot decode payload as test or event"
        )
      }
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .test(let payload):
        try container.encode(payload)
      case .event(let payload):
        try container.encode(payload)
      }
    }
  }
}

// MARK: - Test payload (kind: "test")

/// Payload for test definition records.
/// Defines a test suite or function.
struct TestPayload: Codable, Sendable {
  /// User-readable display name (e.g., "should include all required headers")
  let displayName: String?

  /// Unique identifier for the test (e.g., "LLMClientsTests.CloudClientTests/HeaderBuilding")
  let id: String?

  /// Type of test: suite or function
  let kind: TestKind?

  /// Function/class name (e.g., "includesAllRequiredHeadersWithToken()")
  let name: String?

  /// Whether this is a parameterized test
  let isParameterized: Bool?

  /// Test cases for parameterized tests
  let _testCases: [TestCase]?

  /// Source location
  let sourceLocation: SourceLocation?

  enum TestKind: String, Codable, Sendable {
    case suite
    case function
  }
}

/// A test case for parameterized tests.
struct TestCase: Codable, Sendable, Hashable {
  /// Display name for this test case argument (e.g., "\"Hello\"")
  let displayName: String

  /// Unique identifier for this test case
  let id: String
}

/// Source code location.
struct SourceLocation: Codable, Sendable {
  let _filePath: String?
  let column: Int?
  let fileID: String?
  let line: Int?
}

// MARK: - Event payload (kind: "event")

/// Payload for event records.
/// Records test execution events like start/end.
struct EventPayload: Codable, Sendable {
  /// Type of event
  let kind: EventKind?

  /// Test ID this event relates to
  let testID: String?

  /// Test case for parameterized test events
  let _testCase: TestCase?

  /// Event messages
  let messages: [EventMessage]?

  /// Issue detail carried by `issueRecorded` events.
  /// 用于区分「真实失败」与「已知问题（withKnownIssue）」，缺失时按失败处理。
  let issue: IssueInfo?

  /// 第几次执行，从 1 开始。
  ///
  /// `swift test --maximum-repetitions N` 重复执行用例时，6.4 起的事件流会在
  /// `testCaseStarted` / `issueRecorded` / `testCaseEnded` 上带这个字段；
  /// 更早的事件流（以及 `--event-stream-version 0`）没有它。
  let iteration: Int?

  /// Timestamp of the event
  let instant: Instant?

  enum EventKind: String, Codable, Sendable {
    case runStarted
    case runEnded
    case testStarted
    case testEnded
    case testCaseStarted
    case testCaseEnded
    case testSkipped
    case issueRecorded
  }
}

/// A message in an event.
struct EventMessage: Codable, Sendable {
  let symbol: String?
  let text: String?
}

/// Detail of an issue recorded during a test.
///
/// Swift Testing 对 `withKnownIssue` 包裹产生的问题会给出 `isFailure == false` /
/// `isKnown == true`，warning 级别的问题同样是 `isFailure == false`——
/// 这类问题不应让测试判为失败。
struct IssueInfo: Codable, Sendable {
  /// 该问题是否让测试判为失败。已知问题与 warning 为 `false`。
  let isFailure: Bool?

  /// 该问题是否被 `withKnownIssue` 标记为已知。
  let isKnown: Bool?

  /// 问题级别，如 `error` / `warning`。
  let severity: String?

  /// 是否是不该判为失败的问题（已知问题或 warning）。
  ///
  /// 字段随 Swift 版本演进：6.3 起同时给出 `isFailure` 与 `isKnown`，更早的版本只有 `isKnown`，
  /// 因此逐级回退；两者都缺失时交由调用方按 message symbol 兜底判断。
  var isNonFailing: Bool {
    if let isFailure {
      return !isFailure
    }
    return isKnown == true
  }
}

/// Timestamp information.
struct Instant: Codable, Sendable {
  let absolute: Double?
  let since1970: Double?
}
