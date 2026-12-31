import XCTest
@testable import NotchX

@MainActor
final class AgentHostLifecycleTests: XCTestCase {
    func testCompactSelectionPriorityMatrix() {
        func resolve(_ active: ActiveModule? = nil, explicit: ActiveModule? = nil, hold: ActiveModule? = nil,
                     attention: Bool = false, media: Bool = false, playing: Bool = false,
                     battery: Bool = true, compact: Bool = true, running: Bool = false,
                     order: [ModuleType] = ModuleType.allCases) -> ActiveModule? {
            CompactModuleSelection.resolve(active: active, explicitSelection: explicit, presentationHold: hold,
                hasVerifiedAgentAttention: attention, hasMedia: media, mediaIsPlaying: playing,
                batteryEnabled: battery, isCompact: compact, hasVerifiedAgentActivity: running, order: order)
        }
        XCTAssertEqual(resolve(media: true), .builtIn(.battery))
        XCTAssertEqual(resolve(media: true, playing: true), .builtIn(.nowPlaying))
        XCTAssertEqual(resolve(attention: true, media: true, playing: true), .builtIn(.agent))
        XCTAssertEqual(resolve(running: true), .builtIn(.agent))
        XCTAssertEqual(resolve(media: true, playing: true, running: true, order: [.agent, .nowPlaying]), .builtIn(.agent))
        XCTAssertEqual(resolve(media: true, playing: true, running: true), .builtIn(.nowPlaying))
        XCTAssertEqual(resolve(hold: .builtIn(.shelf), running: true), .builtIn(.shelf))
        XCTAssertEqual(resolve(explicit: .builtIn(.shelf), media: true, playing: true), .builtIn(.nowPlaying))
        XCTAssertEqual(resolve(explicit: .builtIn(.shelf), attention: true, compact: false), .builtIn(.shelf))
        XCTAssertEqual(resolve(explicit: .builtIn(.shelf), hold: .builtIn(.teleprompter), attention: true, media: true, playing: true), .builtIn(.teleprompter))
        XCTAssertEqual(resolve(), .builtIn(.battery))
        XCTAssertNil(resolve(battery: false))
        XCTAssertNil(resolve(media: true, battery: false))
        XCTAssertEqual(resolve(media: true, playing: true, battery: false), .builtIn(.nowPlaying))
        for module in [ModuleType.weather, .notifications, .connectivity, .volumeHUD, .battery, .shelf, .nowPlaying] {
            XCTAssertEqual(resolve(.builtIn(module), media: true), .builtIn(.battery))
            XCTAssertEqual(resolve(.builtIn(module), media: true, playing: true), .builtIn(.nowPlaying))
            XCTAssertEqual(resolve(.builtIn(module), media: true, compact: false), .builtIn(module))
        }
        XCTAssertEqual(resolve(.builtIn(.volumeHUD), media: true, playing: true, compact: false), .builtIn(.volumeHUD))
    }
}
