import SwiftUI

struct LockView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var didAttemptAutoUnlock = false
    @State private var isUnlocking = false

    private var isDemo: Bool {
        #if DEBUG
        return DemoScreen.current != nil
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack {
            PocketPatternBackdrop()

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        Spacer(minLength: 48)

                        VStack(spacing: 16) {
                            Image(systemName: "lock")
                                .font(.system(size: 30))
                                .foregroundStyle(LedgerColors.onPocket)
                                .frame(width: 68, height: 68)
                                .background(
                                    LedgerColors.onPocket.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                                )
                                .accessibilityHidden(true)

                            Text("Sổ giao dịch")
                                .font(AppFont.hero)
                                .foregroundStyle(LedgerColors.onPocket)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            Task { @MainActor in
                                await performUnlock()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isUnlocking {
                                    ProgressView()
                                        .tint(LedgerColors.pocket)
                                }
                                Text("Mở khóa")
                                    .font(AppFont.strong)
                            }
                            .foregroundStyle(LedgerColors.pocket)
                            .padding(.horizontal, 28)
                            .frame(minWidth: 160, minHeight: 52)
                            .background(
                                LedgerColors.onPocket,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
                        .disabled(isUnlocking)
                        .padding(.top, 8)

                        if let error = AppLock.shared.unlockError {
                            Text(verbatim: error)
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.pocketSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 48)
                    }
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .accessibilityAddTraits(.isModal)
        .task(id: scenePhase) {
            guard !isDemo, scenePhase == .active, !didAttemptAutoUnlock else { return }
            didAttemptAutoUnlock = true
            await performUnlock()
        }
    }

    @MainActor
    private func performUnlock() async {
        guard !isDemo, !isUnlocking else { return }
        isUnlocking = true
        defer { isUnlocking = false }
        await AppLock.shared.unlock()
    }
}

struct CoverView: View {
    var body: some View {
        PocketPatternBackdrop()
            .accessibilityHidden(true)
    }
}

private struct PocketPatternBackdrop: View {
    var body: some View {
        ZStack {
            LedgerColors.pocket
            GuillochePattern(colorIndex: 0)
        }
        .ignoresSafeArea()
    }
}
