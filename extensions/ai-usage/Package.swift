// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "NotchUsage", platforms: [.macOS(.v14)], products: [
    .executable(name: "notch-usage", targets: ["UsageCollector"]),
    .executable(name: "notch-vm", targets: ["VMCollector"]),
    .library(name: "AIUsage", type: .dynamic, targets: ["AIUsageExtension"])
], targets: [
    .target(name: "UsageCore"),
    .executableTarget(name: "UsageCollector", dependencies: ["UsageCore"]),
    .executableTarget(name: "VMCollector", dependencies: []),
    .target(name: "AIUsageExtension", dependencies: ["UsageCore"]),
    .executableTarget(name: "UsageChecks", dependencies: ["UsageCore"], path: "Tests/UsageCoreTests")
])
