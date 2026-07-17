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

@MainActor
public protocol BrowserAccessRequesting: AnyObject {
    func requestAccess() async throws
}

@MainActor
public final class AppleScriptBrowserAccessRequester: BrowserAccessRequesting {
    public init() {}

    public func requestAccess() async throws {
        let sources = [
            "tell application id \"com.apple.Safari\" to get URL of current tab of front window",
            "tell application id \"com.google.Chrome\" to get URL of active tab of front window"
        ]
        var didFail = false
        for source in sources {
            do {
                try executeAndDiscard(source)
            } catch {
                didFail = true
            }
        }
        if didFail { throw BrowserAccessRequestError.executionFailed }
    }

    private func executeAndDiscard(_ source: String) throws {
        guard let script = NSAppleScript(source: source) else {
            throw BrowserAccessRequestError.executionFailed
        }
        var errorInfo: NSDictionary?
        _ = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            throw BrowserAccessRequestError.executionFailed
        }
    }
}

private enum BrowserAccessRequestError: Error {
    case executionFailed
}
