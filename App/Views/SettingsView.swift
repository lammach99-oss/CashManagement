import Combine
import SwiftUI
import UIKit

enum SettingsRoute: Hashable {
    case googleSheet
    case backup
    case setupGuide
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var navigationPath: [SettingsRoute] = Self.initialPath()
    @State private var isUpdatingLock = false
    @State private var lockError: String?
    @State private var referenceNow = Date()
    #if DEBUG
    @State private var demoLockEnabled = true
    @State private var demoHidesAmounts = false
    #endif

    private var sheetSync: SheetSync { SheetSync.shared }
    private var reminders: Reminders { Reminders.shared }
    private var privacy: Privacy { Privacy.shared }

    var body: some View {
        let calendar = LedgerFormat.calendar

        NavigationStack(path: $navigationPath) {
            List {
                Section {
                    NavigationLink(value: SettingsRoute.googleSheet) {
                        SettingsRowLabel(
                            title: "Google Sheet",
                            state: googleSheetStateText,
                            stateColor: googleSheetStateColor,
                            symbol: "tablecells"
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)

                    NavigationLink(value: SettingsRoute.backup) {
                        SettingsRowLabel(
                            title: "Sao lưu",
                            state: backupStateText(calendar: calendar),
                            stateColor: backupStateColor,
                            symbol: "externaldrive"
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } header: {
                    Text("Dữ liệu")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: lockToggleBinding) {
                            SettingsRowLabel(
                                title: "Khóa bằng Face ID",
                                state: effectiveLockEnabled ? "Đang bật" : "Đang tắt",
                                stateColor: LedgerColors.secondaryText,
                                symbol: "faceid"
                            )
                        }
                        .tint(LedgerColors.switchOn)
                        .disabled(isUpdatingLock)

                        if let lockError {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.circle")
                                    .symbolVariant(.none)
                                    .accessibilityHidden(true)
                                Text(verbatim: lockError)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.moneyOut)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)

                    Toggle(isOn: hideAmountsToggleBinding) {
                        SettingsRowLabel(
                            title: "Che số tiền",
                            state: effectiveHidesAmounts ? "Đang bật" : "Đang tắt",
                            stateColor: LedgerColors.secondaryText,
                            symbol: "eye.slash"
                        )
                    }
                    .tint(LedgerColors.switchOn)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } header: {
                    Text("Quyền riêng tư")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }

                if reminders.signatureExpiration != nil || reminders.isDenied {
                    Section {
                        if let expiration = reminders.signatureExpiration {
                            SettingsRowLabel(
                                title: "Chữ ký ứng dụng",
                                state: Reminders.signatureState(expiration, calendar: calendar),
                                stateColor: expiration.timeIntervalSince(referenceNow) <= 86_400
                                    ? LedgerColors.attention : LedgerColors.secondaryText,
                                symbol: "signature"
                            )
                            .accessibilityElement(children: .combine)
                            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                        }

                        if reminders.isDenied {
                            Button {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(url)
                                }
                            } label: {
                                SettingsRowLabel(
                                    title: "Thông báo đang tắt",
                                    state: "Mở Cài đặt trên iPhone",
                                    stateColor: LedgerColors.attention,
                                    symbol: "bell.slash"
                                )
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                        }
                    } header: {
                        Text("Lời nhắc")
                            .font(AppFont.sectionHeading)
                            .foregroundStyle(.primary)
                            .textCase(nil)
                    }
                }

                Section {
                    NavigationLink(value: SettingsRoute.setupGuide) {
                        SettingsRowLabel(
                            title: "Hướng dẫn nhận thông báo",
                            state: "Phím tắt ngân hàng và nhập nhanh",
                            stateColor: LedgerColors.secondaryText,
                            symbol: "bell.badge"
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } header: {
                    Text("Hướng dẫn")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }

                Text(verbatim: appVersionText)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .googleSheet:
                    GoogleSheetView(embedded: true)
                case .backup:
                    BackupView()
                case .setupGuide:
                    SetupGuideSheet(embedded: true)
                }
            }
            .onReceive(Publishers.Merge3(
                NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
                NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            ).receive(on: DispatchQueue.main)) { _ in
                referenceNow = Date()
            }
        }
    }

    // MARK: - Row States

    private var googleSheetStateText: String {
        #if DEBUG
        if DemoScreen.current != nil {
            return "Quản lý tài chính"
        }
        #endif
        if sheetSync.waitingForRestore { return "Đang chờ khôi phục" }
        switch sheetSync.status {
        case .disconnected:
            return "Chưa kết nối"
        case .syncing:
            return "Đang đồng bộ…"
        case .failed:
            return "Lỗi đồng bộ"
        case .idle:
            return sheetSync.spreadsheetName ?? "Đã kết nối"
        }
    }

    private var googleSheetStateColor: Color {
        #if DEBUG
        if DemoScreen.current != nil {
            return LedgerColors.secondaryText
        }
        #endif
        if case .failed = sheetSync.status {
            return LedgerColors.moneyOut
        }
        return LedgerColors.secondaryText
    }

    private func backupStateText(calendar: Calendar) -> String {
        #if DEBUG
        if DemoScreen.current != nil {
            return "Đã sao lưu hôm nay, 08:12"
        }
        #endif
        let backup = BackupStore.shared
        if backup.isWorking {
            return "Đang xử lý…"
        }
        if backup.restorePending {
            return "Mở lại ứng dụng để hoàn tất"
        }
        if sheetSync.waitingForRestore { return "Đang chờ khôi phục" }
        if backup.lastError != nil {
            return "Lỗi sao lưu"
        }
        if !backup.isOn {
            return "Chưa bật"
        }
        if let lastBackup = backup.lastBackup {
            return "Đã sao lưu \(LedgerFormat.backupStatusDate(lastBackup, now: referenceNow, calendar: calendar))"
        }
        return "Đang chờ bản sao lưu đầu tiên"
    }

    private var backupStateColor: Color {
        #if DEBUG
        if DemoScreen.current != nil {
            return LedgerColors.secondaryText
        }
        #endif
        let backup = BackupStore.shared
        if backup.restorePending || backup.lastError != nil {
            return LedgerColors.moneyOut
        }
        return LedgerColors.secondaryText
    }

    private var effectiveLockEnabled: Bool {
        #if DEBUG
        if DemoScreen.current != nil {
            return demoLockEnabled
        }
        #endif
        return AppLock.shared.isEnabled
    }

    private var effectiveHidesAmounts: Bool {
        #if DEBUG
        if DemoScreen.current != nil {
            return demoHidesAmounts
        }
        #endif
        return privacy.hidesAmounts
    }

    private var lockToggleBinding: Binding<Bool> {
        Binding(
            get: { effectiveLockEnabled },
            set: { newValue in
                #if DEBUG
                if DemoScreen.current != nil {
                    demoLockEnabled = newValue
                    return
                }
                #endif
                guard !isUpdatingLock, newValue != AppLock.shared.isEnabled else { return }
                isUpdatingLock = true
                lockError = nil
                Task { @MainActor in
                    defer { isUpdatingLock = false }
                    lockError = await AppLock.shared.setEnabled(newValue)
                }
            }
        )
    }

    private var hideAmountsToggleBinding: Binding<Bool> {
        Binding(
            get: { effectiveHidesAmounts },
            set: { newValue in
                #if DEBUG
                if DemoScreen.current != nil {
                    demoHidesAmounts = newValue
                    return
                }
                #endif
                privacy.hidesAmounts = newValue
            }
        )
    }

    private var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let build, !build.isEmpty {
            return "Sổ giao dịch, phiên bản \(version) (\(build))"
        }
        return "Sổ giao dịch, phiên bản \(version)"
    }

    private static func initialPath() -> [SettingsRoute] {
        #if DEBUG
        switch DemoScreen.current {
        case .backup, .backupRestore:
            return [.backup]
        default:
            return []
        }
        #else
        return []
        #endif
    }
}

private struct SettingsRowLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let state: String
    let stateColor: Color
    let symbol: String

    private let iconSize: CGFloat = 24

    var body: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            IconTile(symbol: symbol, size: iconSize)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: state)
                    .font(AppFont.label)
                    .foregroundStyle(stateColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
