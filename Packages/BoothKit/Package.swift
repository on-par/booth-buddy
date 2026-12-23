// swift-tools-version: 5.9
// BoothKit: all Booth Buddy / Booth Brain logic. The app targets in Apps/ are thin shells.
//
// Module boundaries (enforced by the dependency graph below):
//   BoothProtocol   shared wire models + codec + audio frame format     (no deps)
//   BoothSupport    shared helpers: logging, PCM16, OSC, monotonic clock (no deps)
//   BoothTransport  shared WebSocket client + NW parameters               (Protocol, Support)
//   BoothDesign     shared SwiftUI design tokens and components           (Protocol: pure models for console views)
//   BoothMCP        read-only MCP endpoint and tools for AI apps          (Protocol)
//   BoothBrainCore  macOS server logic                                    (Protocol, Support, Transport, Design, MCP)
//   BoothBuddyKit   iPhone app logic and screens                          (Protocol, Support, Transport, Design)
// BoothBrainCore and BoothBuddyKit never depend on each other.
import PackageDescription

let package = Package(
    name: "BoothKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "BoothProtocol", targets: ["BoothProtocol"]),
        .library(name: "BoothSupport", targets: ["BoothSupport"]),
        .library(name: "BoothTransport", targets: ["BoothTransport"]),
        .library(name: "BoothDesign", targets: ["BoothDesign"]),
        .library(name: "BoothBrainCore", targets: ["BoothBrainCore"]),
        .library(name: "BoothBuddyKit", targets: ["BoothBuddyKit"]),
        .executable(name: "boothbrain", targets: ["boothbrain"]),
        .executable(name: "boothsmoke", targets: ["boothsmoke"]),
    ],
    targets: [
        .target(name: "BoothProtocol"),
        .target(name: "BoothSupport"),
        .target(name: "BoothTransport", dependencies: ["BoothProtocol", "BoothSupport"]),
        .target(name: "BoothDesign", dependencies: ["BoothProtocol"]),
        .target(name: "BoothMCP", dependencies: ["BoothProtocol"]),
        .target(name: "BoothBrainCore", dependencies: ["BoothProtocol", "BoothSupport", "BoothTransport", "BoothDesign", "BoothMCP"]),
        .target(name: "BoothBuddyKit", dependencies: ["BoothProtocol", "BoothSupport", "BoothTransport", "BoothDesign"]),
        .executableTarget(name: "boothbrain", dependencies: ["BoothBrainCore"]),
        .executableTarget(name: "boothsmoke", dependencies: ["BoothProtocol", "BoothSupport", "BoothTransport"]),
    ]
)
