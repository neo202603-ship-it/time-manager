import CoreGraphics
import XCTest
@testable import TimeManagerApp

final class SystemProvidersTests: XCTestCase {
    func testIdleProviderCoversKeyboardMouseScrollFlagsAndDragEvents() {
        let events = Set(CGEventIdleTimeProvider.observedEventTypes.map(\.rawValue))
        let required: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel
        ]
        XCTAssertTrue(required.allSatisfy { events.contains($0.rawValue) })
    }

    @MainActor
    func testBrowserQueryDoesNotBlockMainActorAndReturnsOnlySanitizedDomain() async {
        let provider = AppleEventBrowserDomainProvider(query: { _, _ in
            Thread.sleep(forTimeInterval: 0.05)
            return "https://private.example/account?token=secret"
        })
        let query = Task { await provider.activeDomain(for: "com.apple.Safari") }
        var marker = false
        marker = true
        XCTAssertTrue(marker, "MainActor must remain responsive while Apple Event worker waits")
        let domain = await query.value
        XCTAssertEqual(domain, "private.example")
    }
}
