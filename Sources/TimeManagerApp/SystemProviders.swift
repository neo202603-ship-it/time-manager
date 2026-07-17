import AppKit
import ApplicationServices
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
    public static let observedEventTypes: [CGEventType] = [
        .keyDown,
        .keyUp,
        .flagsChanged,
        .mouseMoved,
        .leftMouseDown,
        .leftMouseUp,
        .rightMouseDown,
        .rightMouseUp,
        .otherMouseDown,
        .otherMouseUp,
        .leftMouseDragged,
        .rightMouseDragged,
        .otherMouseDragged,
        .scrollWheel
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

public final class AppleEventBrowserDomainProvider: BrowserDomainProviding, @unchecked Sendable {
    private static let safariBundleID = "com.apple.Safari"
    private static let chromeBundleID = "com.google.Chrome"

    private let worker = DispatchQueue(label: "com.neo.timemanager.browser-apple-events", qos: .utility)
    private let timeoutTicks: Int32
    private let query: @Sendable (String, Int32) -> String?

    public init(timeout: TimeInterval = 1) {
        timeoutTicks = Int32(max(1, min(timeout * 60, Double(Int32.max))))
        query = Self.queryURL
    }

    init(timeout: TimeInterval = 1, query: @escaping @Sendable (String, Int32) -> String?) {
        timeoutTicks = Int32(max(1, min(timeout * 60, Double(Int32.max))))
        self.query = query
    }

    public func activeDomain(for bundleID: String) async -> String? {
        guard bundleID == Self.safariBundleID || bundleID == Self.chromeBundleID else { return nil }
        let timeoutTicks = timeoutTicks
        let query = query
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                worker.async {
                    let raw = query(bundleID, timeoutTicks)
                    continuation.resume(returning: raw.flatMap(DomainSanitizer.domain(from:)))
                }
            }
        } onCancel: {
            // AESendMessage has a strict bounded timeout. Cancellation discards its result;
            // the serial worker is available again no later than that deadline.
        }
    }

    private static func queryURL(bundleID: String, timeoutTicks: Int32) -> String? {
        var target = AEDesc()
        var event = AppleEvent()
        var reply = AppleEvent()
        var object = AEDesc()
        defer {
            AEDisposeDesc(&target); AEDisposeDesc(&event); AEDisposeDesc(&reply); AEDisposeDesc(&object)
        }

        let targetData = Data(bundleID.utf8)
        guard targetData.withUnsafeBytes({ AECreateDesc(typeApplicationBundleID, $0.baseAddress, $0.count, &target) }) == noErr,
              AECreateAppleEvent(fourCC("core"), fourCC("getd"), &target, AEReturnID(kAutoGenerateReturnID), AETransactionID(kAnyTransactionID), &event) == noErr,
              makeURLSpecifier(bundleID: bundleID, output: &object),
              AEPutParamDesc(&event, keyDirectObject, &object) == noErr,
              AESendMessage(&event, &reply, AESendMode(kAEWaitReply | kAECanInteract), Int(timeoutTicks)) == noErr
        else { return nil }

        var actualType = DescType(typeNull)
        var actualSize = 0
        guard AESizeOfParam(&reply, keyDirectObject, &actualType, &actualSize) == noErr, actualSize > 0 else { return nil }
        var data = Data(count: actualSize)
        var returnedSize = 0
        let status = data.withUnsafeMutableBytes {
            AEGetParamPtr(&reply, keyDirectObject, typeUTF8Text, &actualType, $0.baseAddress, $0.count, &returnedSize)
        }
        guard status == noErr else { return nil }
        return String(data: data.prefix(returnedSize), encoding: .utf8)
    }

    private static func makeURLSpecifier(bundleID: String, output: inout AEDesc) -> Bool {
        var null = AEDesc(descriptorType: typeNull, dataHandle: nil)
        var index = Int32(1)
        var indexDesc = AEDesc()
        var window = AEDesc()
        var tabKey = bundleID == safariBundleID ? fourCC("cTab") : fourCC("acTa")
        var tabKeyDesc = AEDesc()
        var tab = AEDesc()
        var urlKey = bundleID == safariBundleID ? fourCC("pURL") : fourCC("URL ")
        var urlKeyDesc = AEDesc()
        defer {
            AEDisposeDesc(&indexDesc); AEDisposeDesc(&window); AEDisposeDesc(&tabKeyDesc)
            AEDisposeDesc(&tab); AEDisposeDesc(&urlKeyDesc)
        }
        guard AECreateDesc(typeSInt32, &index, MemoryLayout<Int32>.size, &indexDesc) == noErr,
              CreateObjSpecifier(fourCC("cwin"), &null, DescType(formAbsolutePosition), &indexDesc, false, &window) == noErr,
              AECreateDesc(typeType, &tabKey, MemoryLayout<OSType>.size, &tabKeyDesc) == noErr,
              CreateObjSpecifier(cProperty, &window, DescType(formPropertyID), &tabKeyDesc, false, &tab) == noErr,
              AECreateDesc(typeType, &urlKey, MemoryLayout<OSType>.size, &urlKeyDesc) == noErr,
              CreateObjSpecifier(cProperty, &tab, DescType(formPropertyID), &urlKeyDesc, false, &output) == noErr
        else { return false }
        return true
    }

    private static func fourCC(_ value: String) -> OSType {
        value.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }
}
