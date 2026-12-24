import CashCore
import LocalAuthentication
import Observation
import SwiftUI
import UIKit

@Observable final class Privacy {
    static let shared = Privacy()

    var hidesAmounts = !BackupEnvironment.demo && UserDefaults.standard.bool(forKey: "privacy.hidesAmounts") {
        didSet {
            if !BackupEnvironment.demo { UserDefaults.standard.set(hidesAmounts, forKey: "privacy.hidesAmounts") }
        }
    }

    private init() {}
}

@MainActor @Observable final class AppLock {
    static let shared = AppLock()
    private(set) var isEnabled: Bool
    private(set) var isLocked: Bool
    private(set) var isCovered = false

    private var phase: ScenePhase = .inactive
    private var background: ContinuousClock.Instant?
    private var prompt: LAContext?
    private var covers: [UIView] = []

    private init() {
        let enabled = !BackupEnvironment.demo && UserDefaults.standard.bool(forKey: "lock.enabled")
        isEnabled = enabled
        isLocked = enabled
    }

    func setEnabled(_ on: Bool) async -> String? {
        if on == isEnabled { return nil }
        if let error = await authenticate() { return error }
        UserDefaults.standard.set(on, forKey: "lock.enabled")
        isEnabled = on
        isLocked = false
        updateCover()
        return nil
    }

    func unlock() async {
        guard isLocked, await authenticate() == nil else { return }
        isLocked = false
    }

    private func authenticate() async -> String? {
        guard !BackupEnvironment.demo, prompt == nil, phase == .active else { return "Hãy thử lại." }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            return "Hãy đặt mật mã cho iPhone trước khi bật khóa ứng dụng."
        }
        prompt = context
        defer {
            if prompt === context { prompt = nil }
            updateCover()
        }
        let success = try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                       localizedReason: "Mở khóa sổ giao dịch")
        guard success == true, prompt === context, phase != .background else {
            return "Không xác thực được. Hãy thử lại."
        }
        return nil
    }

    func sceneChanged(to phase: ScenePhase) {
        self.phase = phase
        switch phase {
        case .background:
            if background == nil { background = .now }
            prompt?.invalidate()
            prompt = nil
        case .active:
            if isEnabled, let background, LockTiming.expired(after: background.duration(to: .now)) {
                isLocked = true
            }
            background = nil
        default: break
        }
        updateCover()
    }

    private func updateCover() {
        // Cover presented sheets as well as the root view without dismissing drafts.
        isCovered = isEnabled && phase != .active && prompt == nil
        covers.forEach { $0.removeFromSuperview() }
        covers.removeAll()
        guard isCovered else { return }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !window.isHidden && window.windowLevel == .normal {
                let cover = UIView(frame: window.bounds)
                cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cover.backgroundColor = .systemBackground
                cover.accessibilityViewIsModal = true
                window.addSubview(cover)
                covers.append(cover)
            }
        }
    }
}
