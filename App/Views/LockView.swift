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
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 48)

                    VStack(spacing: 14) {
                        Image(systemName: "lock")
                            .symbolVariant(.none)
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)

                        Text("Sổ giao dịch")
                            .font(AppFont.screenTitle)
                            .foregroundStyle(.primary)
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
                                    .tint(LedgerColors.onAccent)
                            }
                            Text("Mở khóa")
                                .font(AppFont.strong)
                        }
                        .foregroundStyle(LedgerColors.onAccent)
                        .padding(.horizontal, 28)
                        .frame(minWidth: 160, minHeight: 50)
                        .background(
                            LedgerColors.action,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
                    .disabled(isUnlocking)
                    .padding(.top, 8)

                    if let error = AppLock.shared.unlockError {
                        Text(verbatim: error)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.moneyOut)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 48)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .readableColumn()
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(LedgerColors.canvas.ignoresSafeArea())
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
        LedgerColors.canvas
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
