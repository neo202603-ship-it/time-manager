import Foundation
import Carbon
import ServiceManagement

public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notFound
    case notRegistered
    case unknown
}

@MainActor
public protocol LoginItemManaging: AnyObject {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
protocol MainAppServiceProviding: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

@MainActor
extension SMAppService: MainAppServiceProviding {}

@MainActor
public final class LoginItemManager: LoginItemManaging {
    private let service: any MainAppServiceProviding

    public convenience init() {
        self.init(service: SMAppService.mainApp)
    }

    init(service: any MainAppServiceProviding) {
        self.service = service
    }

    public var status: LoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .unknown
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard status != .enabled else { return }
            try service.register()
        } else {
            guard status != .notRegistered else { return }
            try service.unregister()
        }
    }
}

@MainActor
public protocol LoginItemPreferenceStoring: AnyObject {
    var recordedChoice: Bool? { get set }
}

@MainActor
public final class UserDefaultsLoginItemPreferenceStore: LoginItemPreferenceStoring {
    private static let choiceKey = "loginItemSuggestionChoice"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var recordedChoice: Bool? {
        get {
            guard defaults.object(forKey: Self.choiceKey) != nil else { return nil }
            return defaults.bool(forKey: Self.choiceKey)
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.choiceKey)
            } else {
                defaults.removeObject(forKey: Self.choiceKey)
            }
        }
    }
}

public protocol BrowserAccessRequesting: Sendable {
    func requestAccess() async throws
}

enum AutomationPermissionStatus: Equatable, Sendable {
    case allowed
    case denied
    case targetUnavailable
    case failed
}

protocol AutomationPermissionChecking: Sendable {
    func determinePermission(bundleIdentifier: String) -> OSStatus
}

struct AppleEventAutomationPermissionChecker: AutomationPermissionChecking {
    func determinePermission(bundleIdentifier: String) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        guard let addressDescriptor = target.aeDesc else { return OSStatus(paramErr) }
        return AEDeterminePermissionToAutomateTarget(
            addressDescriptor,
            AEEventClass(kAECoreSuite),
            AEEventID(kAEGetData),
            true
        )
    }
}

protocol AutomationPermissionExecuting: Sendable {
    func determinePermission(for bundleIdentifier: String) async -> AutomationPermissionStatus
}

final class SerialAutomationPermissionExecutor: AutomationPermissionExecuting, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.neo.timemanager.automation-permission")
    private let checker: any AutomationPermissionChecking

    convenience init() {
        self.init(checker: AppleEventAutomationPermissionChecker())
    }

    init(checker: any AutomationPermissionChecking) {
        self.checker = checker
    }

    func determinePermission(for bundleIdentifier: String) async -> AutomationPermissionStatus {
        await withCheckedContinuation { continuation in
            queue.async { [checker] in
                let status = checker.determinePermission(bundleIdentifier: bundleIdentifier)
                continuation.resume(returning: Self.map(status))
            }
        }
    }

    private static func map(_ status: OSStatus) -> AutomationPermissionStatus {
        switch status {
        case noErr: .allowed
        case OSStatus(errAEEventNotPermitted): .denied
        case OSStatus(procNotFound): .targetUnavailable
        default: .failed
        }
    }
}

public final class AppleEventBrowserAccessRequester: BrowserAccessRequesting, Sendable {
    private let executor: any AutomationPermissionExecuting

    public convenience init() {
        self.init(executor: SerialAutomationPermissionExecutor())
    }

    init(executor: any AutomationPermissionExecuting) {
        self.executor = executor
    }

    public func requestAccess() async throws {
        let bundleIdentifiers = [
            "com.apple.Safari",
            "com.google.Chrome"
        ]
        var didFail = false
        for bundleIdentifier in bundleIdentifiers {
            if await executor.determinePermission(for: bundleIdentifier) != .allowed {
                didFail = true
            }
        }
        if didFail { throw BrowserAccessRequestError.executionFailed }
    }
}

private enum BrowserAccessRequestError: Error {
    case executionFailed
}
