import Foundation
import Observation
import UIKit

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Theo máy"
        case .light: return "Sáng"
        case .dark: return "Tối"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor @Observable final class Appearance {
    static let shared = Appearance()

    private static let storageKey = "appearance.mode"

    var mode: AppAppearance {
        didSet {
            guard mode != oldValue else { return }
            if !BackupEnvironment.demo {
                UserDefaults.standard.set(mode.rawValue, forKey: Self.storageKey)
            }
            apply()
        }
    }

    private init() {
        if BackupEnvironment.demo {
            mode = .system
        } else if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
                  let saved = AppAppearance(rawValue: raw) {
            mode = saved
        } else {
            mode = .system
        }

        let center = NotificationCenter.default
        // Use queue: nil so new windows (including lock cover and sheets) are styled before drawing.
        for name in [
            UIWindow.didBecomeVisibleNotification,
            UIWindow.didBecomeKeyNotification
        ] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        if let window = note.object as? UIWindow {
                            self?.apply(to: window)
                        } else {
                            self?.apply()
                        }
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.apply()
                    }
                }
            }
        }

        for name in [
            UIScene.willConnectNotification,
            UIScene.didActivateNotification
        ] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        if let scene = note.object as? UIWindowScene {
                            self?.apply(to: scene)
                        } else {
                            self?.apply()
                        }
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.apply()
                    }
                }
            }
        }
    }

    func apply() {
        let style = mode.interfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    func apply(to scene: UIWindowScene) {
        let style = mode.interfaceStyle
        for window in scene.windows where window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
    }

    func apply(to window: UIWindow) {
        let style = mode.interfaceStyle
        if window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
    }
}
