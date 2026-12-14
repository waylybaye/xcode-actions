// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
  name: "TestReporter",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "test-reporter", targets: ["TestReporter"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.3.0"),
  ],
  targets: [
    .executableTarget(
      name: "TestReporter",
      dependencies: [
        .product(name: "ArgumentParser", package: "swift-argument-parser")
      ]
    ),
    .testTarget(
      name: "TestReporterTests",
      dependencies: ["TestReporter"]
    )
  ],
  swiftLanguageModes: [.v6]
)
