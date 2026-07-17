import AppKit
import CoreGraphics
import TimeManagerCore

public struct WorkspaceFrontmostAppProvider: FrontmostAppProviding {
    public init() {}

    public func currentApp() async -> ActivityIdentity? {
        await MainActor.run {
            guard let application = NSWorkspace.shared.frontmostApplication,
                  let bundleID = application.bundleIdentifier
            else {
                return nil
            }

            return ActivityIdentity(
                appBundleID: bundleID,
                appName: application.localizedName ?? bundleID,
                domain: nil
            )
        }
    }
}

public struct CGEventIdleTimeProvider: IdleTimeProviding {
    private static let observedEventTypes: [CGEventType] = [
        .keyDown,
        .mouseMoved,
        .leftMouseDown,
        .rightMouseDown
    ]

    public init() {}

    public func secondsSinceLastInput() -> TimeInterval {
        Self.observedEventTypes
            .map {
                CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: $0
                )
            }
            .min() ?? 0
    }
}

public struct AppleScriptBrowserDomainProvider: BrowserDomainProviding {
    private static let safariBundleID = "com.apple.Safari"
    private static let chromeBundleID = "com.google.Chrome"

    public init() {}

    public func activeDomain(for bundleID: String) async -> String? {
        guard let source = scriptSource(for: bundleID) else { return nil }

        return await MainActor.run {
            guard let script = NSAppleScript(source: source) else { return nil }
            return script.executeAndReturnError(nil).stringValue
                .flatMap(DomainSanitizer.domain(from:))
        }
    }

    private func scriptSource(for bundleID: String) -> String? {
        switch bundleID {
        case Self.safariBundleID:
            return "tell application id \"com.apple.Safari\" to get URL of current tab of front window"
        case Self.chromeBundleID:
            return "tell application id \"com.google.Chrome\" to get URL of active tab of front window"
        default:
            return nil
        }
    }
}
