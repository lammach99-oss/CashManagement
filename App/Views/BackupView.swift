import CashCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
private func restoreSheetEffect(connected: Bool) -> String {
    guard connected else { return "" }
    if BackupStore.shared.needsJoin { return " Dữ liệu trên Google Sheet không thay đổi." }
    return " Khi đồng bộ, máy chỉ yêu cầu xóa trên Google Sheet những giao dịch và lần mua bán vàng máy đã biết nhưng không có trong bản khôi phục. Dòng chỉ có trên Google Sheet vẫn còn."
}

struct BackupView: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    @State private var isLocalBusy = false
    @State private var busyMessage = "Đang xử lý…"
    @State private var localError: String?
    @State private var passwordSheetMode: BackupPasswordMode?
    @State private var showingRestoreSheet = Self.initialShowRestoreSheet()
    @State private var showingRestorePending = false
    @State private var showingGoogleSheet = false
    @State private var confirmingTurnOff = false
    @State private var confirmingPreviousData = false
    @State private var exportedFile: ExportedBackupFile?
    @State private var referenceNow = Date()

    private var sheetSync: SheetSync { SheetSync.shared }

    private var isDemo: Bool {
        #if DEBUG
        return DemoScreen.current != nil
        #else
        return false
        #endif
    }

    private var effectiveIsOn: Bool {
        #if DEBUG
        if DemoScreen.current != nil { return true }
        #endif
        return BackupStore.shared.isOn
    }

    private var effectiveLastBackup: Date? {
        #if DEBUG
        if DemoScreen.current != nil {
            return Self.demoToday(hour: 8, minute: 12)
        }
        #endif
        return BackupStore.shared.lastBackup
    }

    private var effectiveLastError: String? {
        if let localError { return localError }
        #if DEBUG
        if DemoScreen.current != nil { return nil }
        #endif
        return BackupStore.shared.lastError
    }

    private var canUpload: Bool {
        isSheetConnected && !isBusy && !sheetSync.waitingForRestore && !BackupStore.shared.needsJoin
    }

    private var effectivePreviousDataDate: Date? {
        #if DEBUG
        if DemoScreen.current != nil {
            return LedgerFormat.calendar.date(byAdding: .day, value: -3, to: Self.demoToday(hour: 19, minute: 30))
        }
        #endif
        return BackupStore.shared.previousDataDate
    }

    private var effectiveRestorePending: Bool {
        #if DEBUG
        if DemoScreen.current != nil { return false }
        #endif
        return BackupStore.shared.restorePending
    }

    private var isSheetConnected: Bool {
        #if DEBUG
        if DemoScreen.current != nil { return true }
        #endif
        return sheetSync.status != .disconnected
    }

    private var isDeviceSyncOn: Bool {
        #if DEBUG
        if DemoScreen.current == .backup || DemoScreen.current == .backupRestore {
            return false
        }
        #endif
        return DeviceSync.shared.isOn
    }

    private var isBusy: Bool {
        if isLocalBusy { return true }
        #if DEBUG
        if DemoScreen.current != nil { return false }
        #endif
        return BackupStore.shared.isWorking
    }

    private var enableSwitchBinding: Binding<Bool> {
        Binding(
            get: { effectiveIsOn },
            set: { newValue in
                guard !isBusy, !isDemo else { return }
                if newValue {
                    passwordSheetMode = .enable
                } else {
                    confirmingTurnOff = true
                }
            }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        List {
            if sheetSync.waitingForRestore {
                WaitingForRestoreSection { showingRestoreSheet = true }
            }
            statusSection(calendar: calendar)

            if !isSheetConnected {
                noSheetSection
            }

            if effectiveIsOn {
                actionsSection
            }

            if !sheetSync.waitingForRestore { restoreSection(calendar: calendar) }

            if effectiveIsOn {
                turnOffSection
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .backgroundPreferenceValue(ExportAnchor.self) { anchor in
            GeometryReader { proxy in
                ShareSheetPresenter(item: $exportedFile, source: anchor.map { proxy[$0] })
            }
        }
        .navigationTitle("Sao lưu")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $passwordSheetMode) { mode in
            BackupPasswordSheet(mode: mode) {
                localError = nil
                referenceNow = Date()
            }
        }
        .sheet(isPresented: $showingRestoreSheet, onDismiss: {
            syncRestorePending()
        }) {
            BackupRestoreSheet(isSheetConnected: isSheetConnected)
        }
        .sheet(isPresented: $showingGoogleSheet) {
            GoogleSheetView()
        }
        .fullScreenCover(isPresented: $showingRestorePending) {
            RestorePendingView()
                .interactiveDismissDisabled(true)
        }
        .onAppear {
            BackupStore.shared.refreshPreviousDate()
            syncRestorePending()
        }
        .onChange(of: effectiveRestorePending) { _, _ in
            syncRestorePending()
        }
        .onLedgerRefresh {
            referenceNow = Date()
        }
    }

    // MARK: - Sections

    private func statusSection(calendar: Calendar) -> some View {
        Section {
            if isBusy {
                HStack(spacing: 12) {
                    ProgressView()
                        .frame(width: iconSize)
                    Text(verbatim: busyMessage)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            } else if let error = effectiveLastError {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .foregroundStyle(LedgerColors.moneyOut)
                            .frame(width: iconSize)
                            .accessibilityHidden(true)
                        Text(verbatim: error)
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)

                    if localError == nil, BackupStore.shared.canRetryUpload, effectiveIsOn, canUpload {
                        Button {
                            handleBackUpNow()
                        } label: {
                            Text("Thử lại")
                                .font(AppFont.strong)
                                .foregroundStyle(.primary)
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }
                .padding(.vertical, 2)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            } else if effectiveIsOn {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "checkmark.circle")
                        .symbolVariant(.none)
                        .font(AppFont.heading)
                        .foregroundStyle(LedgerColors.moneyIn)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        if let lastBackup = effectiveLastBackup {
                            Text(verbatim: "Đã sao lưu \(LedgerFormat.lastSyncDateTime(lastBackup, now: referenceNow, calendar: calendar))")
                                .font(AppFont.strong)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Đã bật sao lưu")
                                .font(AppFont.strong)
                                .foregroundStyle(.primary)
                            Text("Đang chờ bản sao lưu đầu tiên.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Chưa bật")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                    Text("Sao lưu mã hóa dữ liệu bằng mật khẩu riêng của bạn trước khi lưu vào Google Sheet hoặc xuất ra file.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if !effectiveIsOn {
                Toggle(isOn: enableSwitchBinding) {
                    Text("Bật sao lưu")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                }
                .tint(LedgerColors.switchOn)
                .frame(minHeight: 44)
                .disabled(isBusy)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        }
    }

    private var noSheetSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "tablecells")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    Text("Chưa kết nối Google Sheet. Bản sao lưu khi đó chỉ tồn tại dưới dạng file khi bạn xuất thủ công.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                Button {
                    showingGoogleSheet = true
                } label: {
                    Text("Kết nối Google Sheet")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
            .padding(.vertical, 2)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                handleBackUpNow()
            } label: {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: "arrow.triangle.2.circlepath",
                        size: iconSize,
                        tint: canUpload ? .primary : LedgerColors.secondaryText
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sao lưu ngay")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(canUpload ? .primary : LedgerColors.secondaryText)
                        if BackupStore.shared.needsJoin {
                            Text("Hãy tham gia đồng bộ trước khi sao lưu lên Google Sheet.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canUpload)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            Button {
                handleExportFile()
            } label: {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: "square.and.arrow.up",
                        size: iconSize,
                        tint: isBusy ? LedgerColors.secondaryText : .primary
                    )
                    Text("Xuất file")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(isBusy ? LedgerColors.secondaryText : .primary)
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .anchorPreference(key: ExportAnchor.self, value: .bounds) { $0 }
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            Button {
                guard !isBusy, !isDemo else { return }
                passwordSheetMode = .change
            } label: {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: "key",
                        size: iconSize,
                        tint: isBusy ? LedgerColors.secondaryText : .primary
                    )
                    Text("Đổi mật khẩu")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(isBusy ? LedgerColors.secondaryText : .primary)
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    private func restoreSection(calendar: Calendar) -> some View {
        let syncBlocksRestore = isDeviceSyncOn
        let restoreDisabled = isBusy || syncBlocksRestore

        return Section {
            Button {
                guard !restoreDisabled else { return }
                showingRestoreSheet = true
            } label: {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: "arrow.counterclockwise",
                        size: iconSize,
                        tint: restoreDisabled ? LedgerColors.secondaryText : .primary
                    )
                    Text("Khôi phục")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(restoreDisabled ? LedgerColors.secondaryText : .primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(restoreDisabled)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            if let previousDate = effectivePreviousDataDate {
                Button {
                    guard !restoreDisabled, !isDemo else { return }
                    confirmingPreviousData = true
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Quay về dữ liệu trước khi khôi phục")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(restoreDisabled ? LedgerColors.secondaryText : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: "Đã lưu \(LedgerFormat.lastSyncDateTime(previousDate, now: referenceNow, calendar: calendar))")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(restoreDisabled)
                .confirmationDialog(
                    "Quay về dữ liệu trước khi khôi phục?",
                    isPresented: $confirmingPreviousData,
                    titleVisibility: .visible
                ) {
                    Button("Quay về dữ liệu cũ", role: .destructive) {
                        handleStagePreviousData()
                    }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text(verbatim: "Dữ liệu trên máy này sẽ trở về trước lần khôi phục gần nhất. Hãy mở lại ứng dụng để hoàn tất."
                         + restoreSheetEffect(connected: isSheetConnected))
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if syncBlocksRestore {
                Text("Hãy tắt Đồng bộ thiết bị trên máy này trước khi khôi phục dữ liệu.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
            }
        }
    }

    private var turnOffSection: some View {
        Section {
            Button(role: .destructive) {
                guard !isBusy, !isDemo else { return }
                confirmingTurnOff = true
            } label: {
                Text("Tắt sao lưu")
                    .font(AppFont.rowTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .disabled(isBusy)
            .confirmationDialog(
                "Tắt sao lưu?",
                isPresented: $confirmingTurnOff,
                titleVisibility: .visible
            ) {
                Button("Tắt sao lưu", role: .destructive) {
                    handleTurnOff()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Các bản sao lưu đã có trong Google Sheet vẫn được giữ lại.")
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    // MARK: - Actions

    @MainActor
    private func handleBackUpNow() {
        guard canUpload, !isDemo else { return }
        isLocalBusy = true
        busyMessage = "Đang sao lưu…"
        localError = nil
        Task { @MainActor in
            defer { isLocalBusy = false }
            do {
                try await BackupStore.shared.backUpNow()
                referenceNow = Date()
            } catch {
                if BackupStore.shared.uploadError == nil { localError = error.localizedDescription }
            }
        }
    }

    @MainActor
    private func handleExportFile() {
        guard !isBusy, !isDemo else { return }
        isLocalBusy = true
        busyMessage = "Đang xuất file…"
        localError = nil
        Task { @MainActor in
            defer { isLocalBusy = false }
            do {
                let url = try await BackupStore.shared.exportFile()
                exportedFile = ExportedBackupFile(url: url)
            } catch {
                localError = error.localizedDescription
            }
        }
    }

    @MainActor
    private func handleTurnOff() {
        guard !isBusy, !isDemo else { return }
        do {
            try BackupStore.shared.turnOff()
            localError = nil
        } catch {
            localError = error.localizedDescription
        }
    }

    @MainActor
    private func handleStagePreviousData() {
        guard !isBusy, !isDeviceSyncOn, !isDemo else { return }
        do {
            try BackupStore.shared.stagePreviousData()
            localError = nil
            syncRestorePending()
        } catch {
            localError = error.localizedDescription
        }
    }

    @MainActor
    private func syncRestorePending() {
        if effectiveRestorePending && !showingRestoreSheet {
            showingRestorePending = true
        }
    }

    private static func initialShowRestoreSheet() -> Bool {
        #if DEBUG
        return DemoScreen.current == .backupRestore
        #else
        return false
        #endif
    }

    #if DEBUG
    fileprivate static func demoToday(hour: Int, minute: Int) -> Date {
        let calendar = LedgerFormat.calendar
        let today = calendar.startOfDay(for: Date())
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: today) ?? today
    }
    #endif
}

// MARK: - Password Sheet

private enum BackupPasswordMode: String, Identifiable {
    case enable
    case change

    var id: String { rawValue }

    var title: String {
        switch self {
        case .enable: return "Bật sao lưu"
        case .change: return "Đổi mật khẩu"
        }
    }

    var actionTitle: String {
        switch self {
        case .enable: return "Bật sao lưu"
        case .change: return "Đổi mật khẩu"
        }
    }
}

private struct BackupPasswordSheet: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    @Environment(\.dismiss) private var dismiss

    let mode: BackupPasswordMode
    let onSuccess: @MainActor () -> Void

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var isSubmitting = false
    @State private var submitError: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case password
        case confirm
    }

    private var validationError: String? {
        if !password.isEmpty && password.count < 8 {
            return "Mật khẩu cần ít nhất 8 ký tự."
        }
        if !confirmPassword.isEmpty && confirmPassword != password {
            return "Mật khẩu nhập lại chưa khớp."
        }
        return nil
    }

    private var canSubmit: Bool {
        password.count >= 8 && confirmPassword == password && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            List {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Quên mật khẩu thì không mở được bản sao lưu. Ứng dụng không lấy lại được mật khẩu.")
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        if mode == .change {
                            Text("Các bản sao lưu cũ vẫn mở bằng mật khẩu trước đó.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                VStack(alignment: .leading, spacing: 12) {
                    SecureField("Mật khẩu (ít nhất 8 ký tự)", text: $password,
                                prompt: Text("Mật khẩu (ít nhất 8 ký tự)").foregroundColor(LedgerColors.secondaryText))
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .password)
                        .disabled(isSubmitting)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            focusedField = .confirm
                        }
                        .onChange(of: password) { _, _ in
                            submitError = nil
                        }

                    SecureField("Nhập lại mật khẩu", text: $confirmPassword,
                                prompt: Text("Nhập lại mật khẩu").foregroundColor(LedgerColors.secondaryText))
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .confirm)
                        .disabled(isSubmitting)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            handleSubmit()
                        }
                        .onChange(of: confirmPassword) { _, _ in
                            submitError = nil
                        }

                    if let message = submitError ?? validationError {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: "exclamationmark.circle")
                                .symbolVariant(.none)
                                .frame(width: iconSize)
                                .accessibilityHidden(true)
                            Text(verbatim: message)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                    }
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)

                Button {
                    handleSubmit()
                } label: {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                                .tint(LedgerColors.onAccent)
                        }
                        Text(isSubmitting ? "Đang lưu…" : mode.actionTitle)
                            .font(AppFont.strong)
                    }
                    .foregroundStyle(LedgerColors.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(
                        canSubmit ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                .disabled(!canSubmit)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                    .disabled(isSubmitting)
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting)
    }

    @MainActor
    private func handleSubmit() {
        guard canSubmit else { return }
        focusedField = nil
        isSubmitting = true
        submitError = nil
        let chosen = password
        Task { @MainActor in
            defer { isSubmitting = false }
            do {
                try await BackupStore.shared.setPassword(chosen)
                onSuccess()
                dismiss()
            } catch {
                submitError = error.localizedDescription
            }
        }
    }
}

// MARK: - Restore Sheet

private struct RestoreCopyItem: Identifiable, Hashable {
    let id: String
    let date: Date
    let bytes: Int
    let appVersion: String
    let copy: BackupCopy?

    init(copy: BackupCopy) {
        self.id = copy.id
        self.date = copy.date
        self.bytes = copy.bytes
        self.appVersion = copy.appVersion
        self.copy = copy
    }

    #if DEBUG
    init(id: String, date: Date, bytes: Int, appVersion: String) {
        self.id = id
        self.date = date
        self.bytes = bytes
        self.appVersion = appVersion
        self.copy = nil
    }
    #endif
}

private enum RestoreSource: Hashable {
    case sheetCopy(RestoreCopyItem)
    case file(URL)
}

struct BackupRestoreSheet: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    @Environment(\.dismiss) private var dismiss

    let isSheetConnected: Bool

    @State private var copies: [RestoreCopyItem] = []
    @State private var isLoadingCopies = false
    @State private var loadError: String?
    @State private var showingFileImporter = false
    @State private var fileError: String?
    @State private var navigationPath: [RestoreSource] = []
    @State private var isRestoring = false
    @State private var referenceNow = Date()

    private var allowedTypes: [UTType] {
        var types: [UTType] = []
        if let custom = UTType(filenameExtension: "sogiaodich") {
            types.append(custom)
        }
        types.append(.data)
        types.append(.item)
        return types
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        NavigationStack(path: $navigationPath) {
            List {
                if isSheetConnected {
                    Section {
                        if isLoadingCopies {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .frame(width: iconSize)
                                Text("Đang tải danh sách bản sao lưu…")
                                    .font(AppFont.body)
                                    .foregroundStyle(LedgerColors.secondaryText)
                            }
                            .frame(minHeight: 44)
                            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                        } else if let loadError {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "exclamationmark.circle")
                                        .symbolVariant(.none)
                                        .foregroundStyle(LedgerColors.moneyOut)
                                        .frame(width: iconSize)
                                        .accessibilityHidden(true)
                                    Text(verbatim: loadError)
                                        .font(AppFont.body)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Button {
                                    Task { await loadCopies() }
                                } label: {
                                    Text("Thử lại")
                                        .font(AppFont.strong)
                                        .foregroundStyle(.primary)
                                        .frame(minHeight: 44, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                        } else if copies.isEmpty {
                            Text("Chưa có bản sao lưu nào trong Google Sheet.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .padding(.vertical, 4)
                                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(LedgerColors.canvas)
                        } else {
                            ForEach(copies) { item in
                                Button {
                                    navigationPath.append(.sheetCopy(item))
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: LedgerFormat.backupCopyDate(item.date, now: referenceNow, calendar: calendar))
                                                .font(AppFont.rowTitle)
                                                .foregroundStyle(.primary)
                                                .monospacedDigit()
                                                .fixedSize(horizontal: false, vertical: true)

                                            Text(verbatim: copyMetadata(item))
                                                .font(AppFont.label)
                                                .foregroundStyle(LedgerColors.secondaryText)
                                                .monospacedDigit()
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        Image(systemName: "chevron.right")
                                            .symbolVariant(.none)
                                            .font(AppFont.caption)
                                            .foregroundStyle(LedgerColors.secondaryText)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.vertical, 2)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityElement(children: .combine)
                                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                                .listRowSeparatorTint(LedgerColors.separator)
                                .listRowBackground(LedgerColors.canvas)
                            }
                        }
                    } header: {
                        Text("Bản sao lưu trên Google Sheet")
                            .font(AppFont.sectionHeading)
                            .foregroundStyle(LedgerColors.accent)
                            .textCase(nil)
                    }
                }

                Section {
                    Button {
                        fileError = nil
                        showingFileImporter = true
                    } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "doc.badge.plus", size: iconSize)
                            Text("Chọn file")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)

                    if let fileError {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: "exclamationmark.circle")
                                .symbolVariant(.none)
                                .frame(width: iconSize)
                                .accessibilityHidden(true)
                            Text(verbatim: fileError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(LedgerColors.canvas)
                    }
                } header: {
                    Text("Từ file sao lưu")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .navigationTitle("Khôi phục")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                    .disabled(isRestoring)
                }
            }
            .navigationDestination(for: RestoreSource.self) { source in
                BackupRestoreConfirmView(
                    source: source,
                    isSheetConnected: isSheetConnected,
                    referenceNow: referenceNow,
                    isRestoring: $isRestoring
                ) {
                    dismiss()
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: allowedTypes
            ) { result in
                switch result {
                case .success(let url):
                    fileError = nil
                    navigationPath.append(.file(url))
                case .failure(let error):
                    fileError = error.localizedDescription
                }
            }
        }
        .interactiveDismissDisabled(isRestoring)
        .task {
            await loadCopies()
        }
    }

    private func copyMetadata(_ item: RestoreCopyItem) -> String {
        let size = LedgerFormat.byteSize(item.bytes)
        if !item.appVersion.isEmpty {
            return "\(size), phiên bản \(item.appVersion)"
        }
        return size
    }

    @MainActor
    private func loadCopies() async {
        #if DEBUG
        if DemoScreen.current != nil {
            let calendar = LedgerFormat.calendar
            let todayMorning = BackupView.demoToday(hour: 8, minute: 12)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: BackupView.demoToday(hour: 20, minute: 45)) ?? todayMorning
            let fiveDaysAgo = calendar.date(byAdding: .day, value: -5, to: BackupView.demoToday(hour: 9, minute: 10)) ?? todayMorning
            copies = [
                RestoreCopyItem(id: "demo-1", date: todayMorning, bytes: 148_480, appVersion: "1.4"),
                RestoreCopyItem(id: "demo-2", date: yesterday, bytes: 144_120, appVersion: "1.4"),
                RestoreCopyItem(id: "demo-3", date: fiveDaysAgo, bytes: 139_264, appVersion: "1.4")
            ]
            return
        }
        #endif

        guard isSheetConnected, !isLoadingCopies else { return }
        isLoadingCopies = true
        loadError = nil
        defer { isLoadingCopies = false }
        do {
            let loaded = try await BackupStore.shared.copies()
            copies = loaded.map(RestoreCopyItem.init(copy:))
            referenceNow = Date()
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct BackupRestoreConfirmView: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    let source: RestoreSource
    let isSheetConnected: Bool
    let referenceNow: Date
    @Binding var isRestoring: Bool
    let onStaged: @MainActor () -> Void

    @State private var password = ""
    @State private var confirmingRestore = false
    @State private var restoreError: String?

    private var isDemo: Bool {
        #if DEBUG
        return DemoScreen.current != nil
        #else
        return false
        #endif
    }

    private var isBusy: Bool {
        if isRestoring { return true }
        #if DEBUG
        if DemoScreen.current != nil { return false }
        #endif
        return BackupStore.shared.isWorking
    }

    private var canContinue: Bool {
        !password.isEmpty && !isBusy
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        List {
            Group {
                switch source {
                case .sheetCopy(let item):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bản sao lưu trên Google Sheet")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Text(verbatim: LedgerFormat.backupCopyDate(item.date, now: referenceNow, calendar: calendar))
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: LedgerFormat.byteSize(item.bytes))
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)

                case .file(let url):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("File sao lưu")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Text(verbatim: url.lastPathComponent)
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            VStack(alignment: .leading, spacing: 10) {
                SecureField("Mật khẩu bản sao lưu", text: $password,
                            prompt: Text("Mật khẩu bản sao lưu").foregroundColor(LedgerColors.secondaryText))
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .disabled(isBusy)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(
                        LedgerColors.controlFill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .onSubmit {
                        if canContinue {
                            confirmingRestore = true
                        }
                    }
                    .onChange(of: password) { _, _ in
                        restoreError = nil
                    }

                if let restoreError {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .frame(width: iconSize)
                            .accessibilityHidden(true)
                        Text(verbatim: restoreError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                }
            }
            .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerColors.canvas)

            Button {
                guard canContinue else { return }
                confirmingRestore = true
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView()
                            .tint(LedgerColors.onAccent)
                    }
                    Text(isBusy ? "Đang khôi phục…" : "Khôi phục")
                        .font(AppFont.strong)
                }
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    canContinue ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
            .disabled(!canContinue)
            .confirmationDialog(
                "Khôi phục dữ liệu?",
                isPresented: $confirmingRestore,
                titleVisibility: .visible
            ) {
                Button("Khôi phục dữ liệu", role: .destructive) {
                    performRestore()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text(verbatim: "Toàn bộ dữ liệu trên máy này sẽ bị thay thế. Dữ liệu hiện tại vẫn được giữ lại để bạn quay về nếu cần."
                     + restoreSheetEffect(connected: isSheetConnected))
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerColors.canvas)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .navigationTitle("Nhập mật khẩu")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isBusy)
    }

    @MainActor
    private func performRestore() {
        guard !isBusy, !isDemo, !password.isEmpty else { return }
        let selected: BackupStore.Source
        switch source {
        case .sheetCopy(let item):
            guard let copy = item.copy else { return }
            selected = .copy(copy)
        case .file(let url):
            selected = .file(url)
        }
        do {
            let restore = try BackupStore.shared.startRestore(selected, password: password)
            isRestoring = true
            restoreError = nil
            Task { @MainActor in
                defer { isRestoring = false }
                do {
                    try await restore.value
                    onStaged()
                } catch { restoreError = error.localizedDescription }
            }
        } catch { restoreError = error.localizedDescription }
    }
}

// MARK: - Full Screen After Staging

struct RestorePendingView: View {
    @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 48
    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 48)

                    Image(systemName: "arrow.clockwise.circle")
                        .symbolVariant(.none)
                        .font(.system(size: symbolSize, weight: .light))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)

                    Text("Mở lại ứng dụng để hoàn tất")
                        .font(AppFont.screenTitle)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Dữ liệu khôi phục đã sẵn sàng. Hãy vuốt từ cạnh dưới lên để mở trình chuyển đổi ứng dụng, vuốt Sổ giao dịch lên để đóng hẳn, rồi mở lại ứng dụng.")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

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
    }
}

// MARK: - Share Sheet

private struct ExportedBackupFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ExportAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct ShareSheetPresenter: UIViewControllerRepresentable {
    @Binding var item: ExportedBackupFile?
    let source: CGRect?

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        guard let item, controller.viewIfLoaded?.window != nil else { return }
        guard controller.presentedItemID != item.id, controller.presentedViewController == nil else { return }
        controller.presentedItemID = item.id
        let targetID = item.id
        let itemBinding = $item
        controller.onDismiss = {
            if itemBinding.wrappedValue?.id == targetID {
                itemBinding.wrappedValue = nil
            }
        }
        let activity = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
        activity.completionWithItemsHandler = { [weak controller] _, _, _, _ in
            Task { @MainActor in
                controller?.presentedItemID = nil
                controller?.onDismiss?()
            }
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = controller.view
            let bounds = controller.view.bounds
            if let source, bounds.intersects(source) {
                popover.sourceRect = bounds.intersection(source)
                popover.permittedArrowDirections = [.up, .down]
            } else {
                popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        controller.present(activity, animated: true)
    }

    final class Controller: UIViewController {
        var presentedItemID: UUID?
        var onDismiss: (@MainActor () -> Void)?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
    }
}
