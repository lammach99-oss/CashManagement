import SwiftData
import SwiftUI
import UIKit

enum SettingsRoute: Hashable {
    case googleSheet
    case deviceSync
    case backup
    case recurring
    case categoryRules
    case setupGuide
}

struct SettingsView: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var navigationPath: [SettingsRoute] = Self.initialPath()
    @State private var isUpdatingLock = false
    @State private var lockError: String?
    @State private var referenceNow = Date()
    @State private var recurringCount = 0
    @State private var categoryRuleCount = 0
    @State private var monthlySummaryEnabled = true
    @State private var errorMessage: String?
    #if DEBUG
    @State private var demoLockEnabled = true
    @State private var demoHidesAmounts = false
    #endif

    private var sheetSync: SheetSync { SheetSync.shared }
    private var deviceSync: DeviceSync { DeviceSync.shared }
    private var reminders: Reminders { Reminders.shared }
    private var privacy: Privacy { Privacy.shared }
    private var appearance: Appearance { Appearance.shared }

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { appearance.mode },
            set: { appearance.mode = $0 }
        )
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        NavigationStack(path: $navigationPath) {
            List {
                Section {
                    Menu {
                        Picker("Chế độ", selection: appearanceBinding) {
                            ForEach(AppAppearance.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        appearanceRowLabel
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chế độ")
                    .accessibilityValue(appearance.mode.title)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } header: {
                    Text("Giao diện")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }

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

                    NavigationLink(value: SettingsRoute.deviceSync) {
                        SettingsRowLabel(
                            title: "Đồng bộ thiết bị",
                            state: deviceSyncStateText(calendar: calendar),
                            stateColor: deviceSyncStateColor,
                            symbol: "arrow.triangle.2.circlepath"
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
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: lockToggleBinding) {
                            SettingsRowLabel(
                                title: "Khóa ứng dụng",
                                state: "Dùng Face ID hoặc mật mã, khóa sau 1 phút.",
                                stateColor: LedgerColors.secondaryText,
                                symbol: "faceid"
                            )
                        }
                        .tint(LedgerColors.switchOn)
                        .disabled(isUpdatingLock)

                        if let lockError {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: "exclamationmark.circle")
                                    .symbolVariant(.none)
                                    .frame(width: iconSize)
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
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }

                Section {
                    NavigationLink(value: SettingsRoute.recurring) {
                        SettingsRowLabel(
                            title: "Khoản lặp lại",
                            state: recurringStateText,
                            stateColor: LedgerColors.secondaryText,
                            symbol: "repeat"
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)

                    NavigationLink(value: SettingsRoute.categoryRules) {
                        SettingsRowLabel(
                            title: "Danh mục tự xếp",
                            state: categoryRuleStateText,
                            stateColor: LedgerColors.secondaryText,
                            symbol: "tag"
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } header: {
                    Text("Tự động")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }

                Section {
                    Toggle(isOn: monthlySummaryToggleBinding) {
                        SettingsRowLabel(
                            title: "Tổng kết hằng tháng",
                            state: "Ngày 1, lúc 8 giờ",
                            stateColor: LedgerColors.secondaryText,
                            symbol: "bell"
                        )
                    }
                    .tint(LedgerColors.switchOn)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)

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
                                state: "Mở Cài đặt trên máy",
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
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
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
                        .foregroundStyle(LedgerColors.accent)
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
            .readableColumn()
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
                    GoogleSheetView(
                        embedded: true,
                        onOpenDeviceSync: {
                            guard navigationPath.last == .googleSheet else { return }
                            if navigationPath.dropLast().last == .deviceSync {
                                navigationPath.removeLast()
                            } else {
                                navigationPath.append(.deviceSync)
                            }
                        }
                    )
                case .deviceSync:
                    DeviceSyncView(
                        embedded: true,
                        onOpenGoogleSheet: {
                            guard navigationPath.last == .deviceSync else { return }
                            if navigationPath.dropLast().last == .googleSheet {
                                navigationPath.removeLast()
                            } else {
                                navigationPath.append(.googleSheet)
                            }
                        },
                        onOpenBackup: {
                            guard navigationPath.last == .deviceSync else { return }
                            navigationPath.append(.backup)
                        }
                    )
                case .backup:
                    BackupView()
                case .recurring:
                    RecurringView()
                case .categoryRules:
                    CategoryRulesView()
                case .setupGuide:
                    SetupGuideSheet(embedded: true)
                }
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onLedgerRefresh {
                reload()
            }
        }
    }

    // MARK: - Row States

    @ViewBuilder
    private var appearanceRowLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "circle.lefthalf.filled", size: iconSize)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Chế độ")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 4) {
                        Text(verbatim: appearance.mode.title)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Image(systemName: "chevron.up.chevron.down")
                            .symbolVariant(.none)
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        } else {
            HStack(alignment: .center, spacing: 12) {
                IconTile(symbol: "circle.lefthalf.filled", size: iconSize)

                Text("Chế độ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Text(verbatim: appearance.mode.title)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Image(systemName: "chevron.up.chevron.down")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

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

    private func deviceSyncStateText(calendar: Calendar) -> String {
        if deviceSync.message?.isEmpty == false { return "Có thay đổi cần kiểm tra" }
        switch deviceSync.state {
        case .joining, .uploading:
            return "Đang đồng bộ"
        case .on(let lastSuccess):
            if sheetSync.status == .syncing {
                return "Đang đồng bộ"
            }
            guard let lastSuccess else { return "Đang bật" }
            return "Đã đồng bộ \(LedgerFormat.lastSyncDateTime(lastSuccess, now: referenceNow, calendar: calendar))"
        case .joinAgain:
            return "Cần tham gia lại"
        case .failed:
            return "Có lỗi"
        case .needsUpdate where deviceSync.isOn:
            return "Cần cập nhật"
        case .off, .needsUpdate, .notConnected, .available, .join:
            return "Đang tắt"
        }
    }

    private var deviceSyncStateColor: Color {
        if deviceSync.message?.isEmpty == false { return LedgerColors.attention }
        if deviceSync.isOn && deviceSync.state == .needsUpdate { return LedgerColors.attention }
        switch deviceSync.state {
        case .joinAgain:
            return LedgerColors.attention
        case .failed:
            return LedgerColors.moneyOut
        case .off, .needsUpdate, .notConnected, .available, .join, .joining, .uploading, .on:
            return LedgerColors.secondaryText
        }
    }

    private func backupStateText(calendar: Calendar) -> String {
        #if DEBUG
        if DemoScreen.current != nil {
            return "Đã sao lưu hôm nay lúc 08:12"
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
            return "Đã sao lưu \(LedgerFormat.lastSyncDateTime(lastBackup, now: referenceNow, calendar: calendar))"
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

    private var recurringStateText: String {
        recurringCount > 0 ? "\(recurringCount) khoản" : "Chưa có"
    }

    private var categoryRuleStateText: String {
        categoryRuleCount > 0 ? "\(categoryRuleCount) quy tắc" : "Chưa có"
    }

    private var monthlySummaryToggleBinding: Binding<Bool> {
        Binding(
            get: { monthlySummaryEnabled },
            set: { newValue in
                guard newValue != monthlySummaryEnabled else { return }
                do {
                    try MonthlySummary.setEnabled(newValue, in: context)
                    monthlySummaryEnabled = newValue
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        )
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            recurringCount = try RecurringStore.load(in: context).count
            categoryRuleCount = try CategoryRuleStore.load(in: context).count
            monthlySummaryEnabled = try MonthlySummary.isEnabled(in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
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
        case .recurring:
            return [.recurring]
        case .categoryRules:
            return [.categoryRules]
        case .syncOff, .syncOn, .syncJoin, .syncAgain, .syncFailed,
              .syncUpdate, .syncDamaged, .syncTakeOver, .syncProgress:
            return [.deviceSync]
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

    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24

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
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
