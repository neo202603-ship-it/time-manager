import Foundation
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

protocol AppleScriptExecuting: Sendable {
    func executeAndDiscard(_ source: String) async -> Bool
}

final class SerialAppleScriptExecutor: AppleScriptExecuting, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.neo.timemanager.apple-script")

    func executeAndDiscard(_ source: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let succeeded = autoreleasepool {
                    guard let script = NSAppleScript(source: source) else { return false }
                    var errorInfo: NSDictionary?
                    _ = script.executeAndReturnError(&errorInfo)
                    return errorInfo == nil
                }
                continuation.resume(returning: succeeded)
            }
        }
    }
}

public final class AppleScriptBrowserAccessRequester: BrowserAccessRequesting, Sendable {
    private let executor: any AppleScriptExecuting

    public convenience init() {
        self.init(executor: SerialAppleScriptExecutor())
    }

    init(executor: any AppleScriptExecuting) {
        self.executor = executor
    }

    public func requestAccess() async throws {
        let sources = [
            "tell application id \"com.apple.Safari\" to get URL of current tab of front window",
            "tell application id \"com.google.Chrome\" to get URL of active tab of front window"
        ]
        var didFail = false
        for source in sources {
            if !(await executor.executeAndDiscard(source)) { didFail = true }
        }
        if didFail { throw BrowserAccessRequestError.executionFailed }
    }
}

private enum BrowserAccessRequestError: Error {
    case executionFailed
}
