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
    private(set) var unlockError: String?

    private(set) var phase: ScenePhase = .inactive
    /// False until the first unlock, so nothing is drawn below the lock at a cold start.
    private(set) var wasUnlocked: Bool
    private var background: ContinuousClock.Instant?
    private var prompt: LAContext?
    @ObservationIgnored private var cover: UIWindow?

    private init() {
        let enabled = !BackupEnvironment.demo && UserDefaults.standard.bool(forKey: "lock.enabled")
        isEnabled = enabled
        isLocked = enabled
        wasUnlocked = !enabled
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
        guard isLocked else { return }
        unlockError = await authenticate()
        guard unlockError == nil else { return }
        isLocked = false
        wasUnlocked = true
        updateCover()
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

    /// A window of its own covers sheets and dialogs too, and keeps what was being typed.
    private func updateCover() {
        isCovered = isEnabled && phase != .active && prompt == nil
        guard isLocked || isCovered else {
            cover?.isHidden = true
            cover = nil
            return
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        // The keyboard has a window above every other one.
        if isLocked { scene.windows.forEach { $0.endEditing(true) } }
        guard cover == nil else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: LockGate())
        host.view.accessibilityViewIsModal = true
        window.rootViewController = host
        window.isHidden = false
        cover = window
    }
}

private struct LockGate: View {
    @State private var lock = AppLock.shared

    var body: some View {
        Group {
            if lock.isLocked { LockView() } else { CoverView() }
        }
        .font(AppFont.body)
        .tint(LedgerColors.accent)
        .environment(\.locale, LedgerFormat.locale)
        // A window outside the SwiftUI scene does not receive the phase by itself.
        .environment(\.scenePhase, lock.phase)
    }
}
