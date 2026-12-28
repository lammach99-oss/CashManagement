import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DeviceSyncView: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    var embedded: Bool = false
    var onOpenGoogleSheet: (() -> Void)? = nil
    var onOpenBackup: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var passwordError: String?
    @State private var actionError: String?
    @State private var updateCheckNote: String?
    @State private var isActionBusy = false
    @State private var busyLabel = "Đang đồng bộ…"
    @State private var didCheckOffState = false
    @State private var showingGoogleSheet = false
    @State private var showingBackupSheet = false
    @State private var showingTakeOverSheet = false
    @State private var pendingTakeOver: String?
    @State private var confirmingTurnOn = false
    @State private var creatingPassword: Bool?
    @State private var confirmingReplace = false
    @State private var confirmingLeave = false
    @State private var copiedConnectionCode = false
    @State private var copyFeedbackCount = 0
    @State private var copyResetTask: Task<Void, Never>?
    @State private var referenceNow = Date()
    @FocusState private var focusedField: PasswordField?

    private var deviceSync: DeviceSync { DeviceSync.shared }
    private var sheetSync: SheetSync { SheetSync.shared }

    private static let minimumPasswordLength = 8
    private static let clipboardExpirationMinutes = 10

    private static let updateSteps: [String] = [
        "Trên máy tính, mở file Google Sheet, chọn Tiện ích mở rộng → Apps Script, thay toàn bộ nội dung file Code.gs bằng bản mới rồi lưu lại.",
        "Chọn Triển khai → Quản lý triển khai → biểu tượng sửa → mục Phiên bản chọn Phiên bản mới → Triển khai."
    ]

    private static let addDeviceSteps: [String] = [
        "Mở Sổ giao dịch trên máy kia, vào Cài đặt → Google Sheet và dán mã kết nối.",
        "Mở Đồng bộ thiết bị trên máy kia và nhập mật khẩu đồng bộ đã đặt trên máy này.",
        "Xác nhận tham gia để tải dữ liệu từ Google Sheet về máy kia."
    ]

    private enum PasswordField: Hashable {
        case password
        case confirm
    }

    private var isDemo: Bool {
        #if DEBUG
        return DemoScreen.current != nil
        #else
        return false
        #endif
    }

    private var hasActionError: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )
    }

    private var turnOnValidationError: String? {
        if !password.isEmpty && password.count < Self.minimumPasswordLength {
            return "Mật khẩu cần ít nhất \(Self.minimumPasswordLength) ký tự."
        }
        if !confirmPassword.isEmpty && confirmPassword != password {
            return "Mật khẩu nhập lại chưa khớp."
        }
        return nil
    }

    private var canTurnOn: Bool {
        password.count >= Self.minimumPasswordLength
            && confirmPassword == password
            && !isActionBusy
    }

    private var canJoin: Bool {
        !password.isEmpty && !isActionBusy
    }

    private var canCopyConnectionCode: Bool {
        isDemo || sheetSync.connectionCode != nil
    }

    var body: some View {
        if embedded {
            syncListContent
        } else {
            NavigationStack {
                syncListContent
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") {
                                dismiss()
                            }
                        }
                    }
            }
        }
    }

    private var syncListContent: some View {
        List {
            if let message = deviceSync.message, !message.isEmpty {
                messageSection(LedgerFormat.hidesAmounts
                    ? "Có thay đổi cần kiểm tra sau khi gộp dữ liệu hai máy. Hiện số tiền để xem chi tiết."
                    : message)
            }

            stateContent
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .navigationTitle("Đồng bộ thiết bị")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: copyFeedbackCount)
        .sheet(isPresented: $showingGoogleSheet) {
            GoogleSheetView()
        }
        .sheet(isPresented: $showingBackupSheet) {
            NavigationStack {
                BackupView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") {
                                showingBackupSheet = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingTakeOverSheet, onDismiss: {
            guard let chosen = pendingTakeOver else { return }
            pendingTakeOver = nil
            guard sheetSync.status != .disconnected else { return }
            performTakeOver(password: chosen)
        }) {
            TakeOverSyncSheet(
                minimumPasswordLength: Self.minimumPasswordLength,
                isDemo: isDemo
            ) { chosenPassword in
                pendingTakeOver = chosenPassword
            }
        }
        .alert("Lỗi dữ liệu", isPresented: hasActionError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        #if DEBUG
        .onAppear {
            if DemoScreen.current == .syncTakeOver { showingTakeOverSheet = true }
        }
        #endif
        .onChange(of: deviceSync.historyEpoch) { _, _ in
            cancelTakeOver()
        }
        .onChange(of: deviceSync.state, initial: true) { oldState, newState in
            if newState == .notConnected || !deviceSync.historyFound ||
                (newState == .joinAgain && oldState != .joinAgain) {
                cancelTakeOver()
            }
            if newState == .available || newState == .join || newState == .joinAgain {
                let creating = newState == .available
                if creatingPassword != creating { clearPasswords() }
                creatingPassword = creating
            }
            referenceNow = Date()
            switch newState {
            case .off:
                startInitialCheckIfNeeded()
            case .on:
                didCheckOffState = false
                clearPasswords()
                updateCheckNote = nil
            default:
                didCheckOffState = false
                if newState != .needsUpdate {
                    updateCheckNote = nil
                }
            }
        }
        .interactiveDismissDisabled(!password.isEmpty || !confirmPassword.isEmpty)
        .onDisappear {
            clearPasswords()
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .onLedgerRefresh {
            referenceNow = Date()
        }
    }

    // MARK: - State Switch

    @ViewBuilder
    private var stateContent: some View {
        switch deviceSync.state {
        case .joining(let done, let total):
            workingSection(title: "Đang tải dữ liệu…", done: done, total: total)

        case .uploading(let done, let total):
            workingSection(title: "Đang gửi dữ liệu…", done: done, total: total)

        case .notConnected:
            notConnectedSection

        case .off:
            if sheetSync.waitingForRestore {
                waitingForRestoreSection
            } else if isActionBusy || sheetSync.status == .syncing || (!didCheckOffState && !isDemo) {
                workingSection(title: "Đang kiểm tra Google Sheet…", done: 0, total: 0)
            } else {
                offFallbackSection
            }

        case .needsUpdate:
            if isActionBusy {
                workingSection(title: "Đang kiểm tra Google Sheet…", done: 0, total: 0)
            } else {
                needsUpdateSection
                if deviceSync.isOn { leaveSection }
            }

        case .available:
            availableSections

        case .join:
            joinSections(isRejoin: false)

        case .joinAgain:
            joinSections(isRejoin: true)
            leaveSection

        case .on(let lastSuccess):
            if isActionBusy || sheetSync.status == .syncing {
                workingSection(title: isActionBusy ? busyLabel : "Đang đồng bộ…", done: 0, total: 0)
            } else {
                onSections(lastSuccess: lastSuccess ?? sheetSync.lastSuccess)
            }

        case .failed(let message):
            if isActionBusy || (deviceSync.isOn && sheetSync.status == .syncing) {
                workingSection(title: isActionBusy ? busyLabel : "Đang đồng bộ…", done: 0, total: 0)
            } else if message == SheetSyncError.syncLayout.localizedDescription {
                recoverySection(
                    title: "Trang Đồng bộ trên Google Sheet bị hỏng",
                    detail: "Trang ẩn lưu dữ liệu đồng bộ trên Google Sheet bị hỏng hoặc đã bị xóa. Hãy kiểm tra dữ liệu trên máy này rồi tạo lại phiên đồng bộ mới."
                )
                if deviceSync.isOn {
                    leaveSection
                }
            } else if message == SheetSyncError.syncFull.localizedDescription {
                recoverySection(
                    title: "Nhật ký đồng bộ đã đầy",
                    detail: "Nhật ký đồng bộ trên Google Sheet đã đạt giới hạn lưu trữ. Hãy dùng dữ liệu của máy này để bắt đầu một phiên đồng bộ mới gọn hơn."
                )
                if deviceSync.isOn {
                    leaveSection
                }
            } else {
                failedSection(message: message)
                if deviceSync.isOn {
                    leaveSection
                }
            }
        }
    }

    // MARK: - Merge Message

    private func messageSection(_ message: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.attention)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    Text(verbatim: message)
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                Button {
                    deviceSync.dismissMessage()
                } label: {
                    Text("Đã hiểu")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    // MARK: - Not Connected / Off / Waiting

    private var notConnectedSection: some View {
        Section {
            Text("Kết nối Google Sheet trước.")
                .font(AppFont.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

            Button {
                openGoogleSheet()
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: "tablecells", size: iconSize)
                    Text("Kết nối Google Sheet")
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
        }
    }

    private var waitingForRestoreSection: some View {
        Section {
            Text(verbatim: SheetSyncError.waiting.localizedDescription)
                .font(AppFont.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

            Button {
                openGoogleSheet()
            } label: {
                HStack(spacing: 12) {
                    IconTile(symbol: "tablecells", size: iconSize)
                    Text("Mở Google Sheet")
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
        }
    }

    private var offFallbackSection: some View {
        Section {
            Text("Chưa kiểm tra được trạng thái đồng bộ trên Google Sheet.")
                .font(AppFont.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

            Button {
                runInitialCheck()
            } label: {
                Text("Kiểm tra lại")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    // MARK: - Script Too Old

    private var needsUpdateSection: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tập lệnh Google Sheet đã cũ")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Cần thay file Code.gs trên máy tính bằng bản mới và triển khai lại rồi mới bật được đồng bộ thiết bị.")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                ForEach(Array(Self.updateSteps.enumerated()), id: \.offset) { index, step in
                    GuideStepRow(number: index + 1, text: step)
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }

                if let updateCheckNote {
                    inlineErrorRow(updateCheckNote)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(LedgerColors.canvas)
                }
            }

            Section {
                primaryActionButton(
                    title: "Kiểm tra lại",
                    isBusy: false,
                    isEnabled: true
                ) {
                    performUpdateCheck()
                }
            }
        }
    }

    // MARK: - Available (Turn On)

    private var availableSections: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("iPhone và iPad sẽ dùng chung dữ liệu qua file Google Sheet này. Máy còn lại sẽ cập nhật khi bạn mở ứng dụng. Thay đổi bạn gõ trực tiếp trong Google Sheet không đồng bộ ngược về ứng dụng.")
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Đặt mật khẩu riêng để mã hóa dữ liệu đồng bộ. Nếu quên mật khẩu, ứng dụng không khôi phục lại được nhưng dữ liệu trên các máy vẫn được giữ nguyên.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    SecureField("Mật khẩu (ít nhất \(Self.minimumPasswordLength) ký tự)", text: $password,
                                prompt: Text("Mật khẩu (ít nhất \(Self.minimumPasswordLength) ký tự)").foregroundColor(LedgerColors.secondaryText))
                        .disabled(isActionBusy)
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .password)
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
                            passwordError = nil
                        }

                    SecureField("Nhập lại mật khẩu", text: $confirmPassword,
                                prompt: Text("Nhập lại mật khẩu").foregroundColor(LedgerColors.secondaryText))
                        .disabled(isActionBusy)
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .confirm)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            if canTurnOn { confirmingTurnOn = true }
                        }
                        .onChange(of: confirmPassword) { _, _ in
                            passwordError = nil
                        }

                    if let message = passwordError ?? turnOnValidationError {
                        inlineErrorRow(message)
                    }
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)

                primaryActionButton(
                    title: isActionBusy ? "Đang bật…" : "Bật đồng bộ",
                    isBusy: isActionBusy,
                    isEnabled: canTurnOn
                ) {
                    confirmingTurnOn = true
                }
                .confirmationDialog("Bật đồng bộ thiết bị?", isPresented: $confirmingTurnOn, titleVisibility: .visible) {
                    Button("Bật đồng bộ") { handleTurnOn() }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text("Dữ liệu trên máy này sẽ được dùng làm bản chung. Giao dịch và giao dịch vàng trong Google Sheet không có trên máy này sẽ bị xóa khỏi Google Sheet, kể cả dòng bạn tự gõ thêm trong các trang của ứng dụng.")
                }
            }
        }
    }

    // MARK: - Join / Join Again

    private func joinSections(isRejoin: Bool) -> some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    if isRejoin {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .symbolVariant(.none)
                                .font(AppFont.body)
                                .foregroundStyle(LedgerColors.attention)
                                .frame(width: iconSize)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Cần tham gia lại")
                                    .font(AppFont.strong)
                                    .foregroundStyle(.primary)
                                Text("Một máy khác đã tạo phiên đồng bộ mới trên file Google Sheet này. Nhập mật khẩu của phiên mới để tiếp tục.")
                                    .font(AppFont.body)
                                    .foregroundStyle(LedgerColors.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text("Google Sheet này đã có dữ liệu đồng bộ. Nhập mật khẩu đồng bộ để tham gia.")
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    SecureField("Mật khẩu đồng bộ", text: $password,
                                prompt: Text("Mật khẩu đồng bộ").foregroundColor(LedgerColors.secondaryText))
                        .disabled(isActionBusy)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .password)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            handleJoinTapped()
                        }
                        .onChange(of: password) { _, _ in
                            passwordError = nil
                        }

                    if let passwordError {
                        inlineErrorRow(passwordError)
                    }
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)

                primaryActionButton(
                    title: isActionBusy ? "Đang kiểm tra…" : (isRejoin ? "Tham gia lại" : "Tham gia"),
                    isBusy: isActionBusy,
                    isEnabled: canJoin
                ) {
                    handleJoinTapped()
                }
                .confirmationDialog(
                    "Thay dữ liệu trên máy này?",
                    isPresented: $confirmingReplace,
                    titleVisibility: .visible
                ) {
                    Button("Thay dữ liệu trên máy này", role: .destructive) {
                        performJoin(replacingLocalData: true)
                    }
                    Button("Xuất bản sao lưu trước") {
                        openBackup()
                    }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text("Toàn bộ dữ liệu trên máy này sẽ bị thay bằng dữ liệu từ Google Sheet. Dữ liệu hai máy sẽ không được gộp lại.")
                }

                if deviceSync.hasLocalData {
                    takeOverRow("Quên mật khẩu? Dùng dữ liệu của máy này")
                }
            }
        }
    }

    // MARK: - Working

    private func workingSection(title: String, done: Int, total: Int) -> some View {
        let clampedDone = total > 0 ? min(max(0, done), total) : 0
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                if total > 0 {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: title)
                                .font(AppFont.strong)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: "\(clampedDone)/\(total)")
                                .font(AppFont.label)
                                .monospacedDigit()
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: title)
                                .font(AppFont.strong)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(verbatim: "\(clampedDone)/\(total)")
                                .font(AppFont.label)
                                .monospacedDigit()
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                    }

                    ProgressView(value: Double(clampedDone), total: Double(total))
                        .tint(LedgerColors.action)
                } else {
                    HStack(spacing: 12) {
                        ProgressView()
                            .frame(width: iconSize)
                        Text(verbatim: title)
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text("Bạn có thể rời trang này trong lúc đồng bộ.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(total > 0 ? "\(clampedDone) trên \(total)" : "Đang xử lý")
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    // MARK: - On

    private func onSections(lastSuccess: Date?) -> some View {
        let calendar = LedgerFormat.calendar
        return Group {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "checkmark.circle")
                        .symbolVariant(.none)
                        .font(AppFont.heading)
                        .foregroundStyle(LedgerColors.moneyIn)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Đã bật đồng bộ")
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)

                        if let lastSuccess {
                            Text(verbatim: "Lần cuối \(LedgerFormat.lastSyncDateTime(lastSuccess, now: referenceNow, calendar: calendar))")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Chưa đồng bộ lần nào")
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

                Button {
                    performSyncNow()
                } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "arrow.triangle.2.circlepath", size: iconSize)
                        Text("Đồng bộ ngay")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            Section {
                Button {
                    copyConnectionCode()
                } label: {
                    HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                        IconTile(
                            symbol: copiedConnectionCode ? "checkmark" : "doc.on.doc",
                            size: iconSize,
                            tint: canCopyConnectionCode ? .primary : LedgerColors.secondaryText
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(copiedConnectionCode ? "Đã sao chép mã kết nối" : "Sao chép mã kết nối")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(canCopyConnectionCode ? .primary : LedgerColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(verbatim: "Mã không hiển thị ở đây và tự xóa khỏi bộ nhớ tạm sau \(Self.clipboardExpirationMinutes) phút.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canCopyConnectionCode)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 8, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                ForEach(Array(Self.addDeviceSteps.enumerated()), id: \.offset) { index, step in
                    GuideStepRow(number: index + 1, text: step)
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }
            } header: {
                Text("Thêm thiết bị")
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(LedgerColors.accent)
                    .textCase(nil)
            }

            Section {
                takeOverRow("Dùng dữ liệu của máy này cho mọi máy")
                leaveButtonRow
            }
        }
    }

    private func takeOverRow(_ title: String) -> some View {
        Button {
            prepareTakeOver()
        } label: {
            Text(verbatim: title)
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isActionBusy)
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }

    // MARK: - Recovery & Failed

    private func recoverySection(title: String, detail: String) -> some View {
        Group {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.attention)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: title)
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(verbatim: detail)
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            Section {
                primaryActionButton(
                    title: "Dùng dữ liệu của máy này cho mọi máy",
                    isBusy: false,
                    isEnabled: true
                ) {
                    prepareTakeOver()
                }
            }
        }
    }

    private func failedSection(message: String) -> some View {
        Group {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.circle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    Text(verbatim: message)
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            Section {
                primaryActionButton(
                    title: "Thử lại",
                    isBusy: false,
                    isEnabled: true
                ) {
                    performSyncNow(retry: true)
                }
            }
        }
    }

    private var leaveSection: some View {
        Section {
            leaveButtonRow
        }
    }

    private var leaveButtonRow: some View {
        Button(role: .destructive) {
            guard !isDemo else { return }
            confirmingLeave = true
        } label: {
            Text("Tắt trên máy này")
                .font(AppFont.rowTitle)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .confirmationDialog(
            "Tắt đồng bộ trên máy này?",
            isPresented: $confirmingLeave,
            titleVisibility: .visible
        ) {
            Button("Tắt trên máy này", role: .destructive) {
                handleLeave()
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Dữ liệu trên máy này vẫn được giữ nguyên nhưng sẽ không còn ghi được lên Google Sheet này. Dữ liệu trong Google Sheet được giữ nguyên và máy khác vẫn tiếp tục đồng bộ bình thường.")
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }

    // MARK: - Shared Rows

    private func inlineErrorRow(_ message: String) -> some View {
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
        .accessibilityElement(children: .combine)
    }

    private func primaryActionButton(
        title: String,
        isBusy: Bool,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView()
                        .tint(LedgerColors.onAccent)
                }
                Text(verbatim: title)
                    .font(AppFont.strong)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                isEnabled ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!isEnabled)
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
        .listRowSeparator(.hidden)
        .listRowBackground(LedgerColors.canvas)
    }

    // MARK: - Helpers

    private func cancelTakeOver() {
        pendingTakeOver = nil
        showingTakeOverSheet = false
    }

    private func clearPasswords() {
        password = ""
        confirmPassword = ""
        passwordError = nil
        focusedField = nil
    }

    private func openGoogleSheet() {
        if let onOpenGoogleSheet {
            onOpenGoogleSheet()
        } else {
            showingGoogleSheet = true
        }
    }

    private func openBackup() {
        if let onOpenBackup {
            onOpenBackup()
        } else {
            showingBackupSheet = true
        }
    }

    // MARK: - Actions

    @MainActor
    private func startInitialCheckIfNeeded() {
        guard !isDemo, deviceSync.state == .off, !sheetSync.waitingForRestore, !didCheckOffState else { return }
        didCheckOffState = true
        runInitialCheck()
    }

    @MainActor
    private func runInitialCheck() {
        guard !isDemo, !isActionBusy else { return }
        isActionBusy = true
        busyLabel = "Đang kiểm tra Google Sheet…"
        actionError = nil
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.syncNow()
                referenceNow = Date()
            } catch {
                if deviceSync.state == .off {
                    actionError = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func performUpdateCheck() {
        guard !isDemo, !isActionBusy else { return }
        let previousState = deviceSync.state
        isActionBusy = true
        busyLabel = "Đang kiểm tra Google Sheet…"
        updateCheckNote = nil
        actionError = nil
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.syncNow()
                referenceNow = Date()
                if deviceSync.state == .needsUpdate {
                    updateCheckNote = "Tập lệnh vẫn ở phiên bản cũ. Hãy chọn Phiên bản mới khi triển khai lại."
                }
            } catch SheetSyncError.outdated {
                updateCheckNote = "Tập lệnh vẫn ở phiên bản cũ. Hãy chọn Phiên bản mới khi triển khai lại."
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func handleTurnOn() {
        guard !isDemo, canTurnOn else { return }
        let previousState = deviceSync.state
        let chosen = password
        passwordError = nil
        actionError = nil
        isActionBusy = true
        busyLabel = "Đang bật đồng bộ…"
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.turnOn(password: chosen)
                clearPasswords()
                referenceNow = Date()
            } catch SheetSyncError.weakPassword {
                passwordError = SheetSyncError.weakPassword.localizedDescription
                focusedField = .password
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func handleJoinTapped() {
        guard !isDemo, canJoin else { return }
        passwordError = nil
        if deviceSync.hasLocalData {
            confirmingReplace = true
        } else {
            performJoin(replacingLocalData: false)
        }
    }

    @MainActor
    private func performJoin(replacingLocalData: Bool) {
        guard !isDemo, !password.isEmpty, !isActionBusy else { return }
        let previousState = deviceSync.state
        let entered = password
        passwordError = nil
        actionError = nil
        isActionBusy = true
        busyLabel = "Đang tải dữ liệu…"
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.join(password: entered, replacingLocalData: replacingLocalData)
                clearPasswords()
                referenceNow = Date()
            } catch SheetSyncError.password {
                passwordError = SheetSyncError.password.localizedDescription
                focusedField = .password
            } catch SheetSyncError.confirmation {
                confirmingReplace = true
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func performSyncNow(retry: Bool = false) {
        guard !isDemo, !isActionBusy else { return }
        let previousState = deviceSync.state
        isActionBusy = true
        busyLabel = "Đang đồng bộ…"
        actionError = nil
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                if retry { try await deviceSync.retry() }
                else { try await deviceSync.syncNow() }
                referenceNow = Date()
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func prepareTakeOver() {
        guard !isDemo, !isActionBusy else { return }
        let previousState = deviceSync.state
        isActionBusy = true
        busyLabel = "Đang kiểm tra Google Sheet…"
        actionError = nil
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.prepareTakeOver()
                showingTakeOverSheet = true
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func performTakeOver(password chosen: String) {
        guard !isDemo, !isActionBusy else { return }
        let previousState = deviceSync.state
        isActionBusy = true
        busyLabel = "Đang gửi dữ liệu…"
        actionError = nil
        Task { @MainActor in
            defer { isActionBusy = false }
            do {
                try await deviceSync.takeOver(password: chosen)
                clearPasswords()
                referenceNow = Date()
            } catch {
                handleUnhandledError(error, previousState: previousState)
            }
        }
    }

    @MainActor
    private func handleLeave() {
        guard !isDemo else { return }
        do {
            try deviceSync.leave()
            clearPasswords()
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func copyConnectionCode() {
        if isDemo {
            showCopiedFeedback()
            return
        }
        guard let code = sheetSync.connectionCode else { return }
        let expiration = Date().addingTimeInterval(TimeInterval(Self.clipboardExpirationMinutes * 60))
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: code]],
            options: [
                .localOnly: false,
                .expirationDate: expiration
            ]
        )
        showCopiedFeedback()
    }

    @MainActor
    private func showCopiedFeedback() {
        copiedConnectionCode = true
        copyFeedbackCount += 1
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            copiedConnectionCode = false
        }
    }

    @MainActor
    private func handleUnhandledError(_ error: Error, previousState: DeviceSync.State) {
        if case .failed(let shown) = deviceSync.state, shown == error.localizedDescription {
            return
        }
        if deviceSync.state != previousState {
            switch deviceSync.state {
            case .failed, .needsUpdate, .join, .joinAgain, .notConnected:
                return
            default:
                break
            }
        }
        actionError = error.localizedDescription
    }
}

// MARK: - Take Over Sheet

private struct TakeOverSyncSheet: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    @Environment(\.dismiss) private var dismiss

    let minimumPasswordLength: Int
    let isDemo: Bool
    let onConfirm: @MainActor (String) -> Void

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var confirmingTakeOver = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case password
        case confirm
    }

    private var validationError: String? {
        if !password.isEmpty && password.count < minimumPasswordLength {
            return "Mật khẩu cần ít nhất \(minimumPasswordLength) ký tự."
        }
        if !confirmPassword.isEmpty && confirmPassword != password {
            return "Mật khẩu nhập lại chưa khớp."
        }
        return nil
    }

    private var canSubmit: Bool {
        password.count >= minimumPasswordLength && confirmPassword == password
    }

    var body: some View {
        NavigationStack {
            List {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.attention)
                        .frame(width: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Dữ liệu trên máy này sẽ được giữ làm bản chuẩn và tải lên Google Sheet trong một phiên mới. Phiên cũ trên Google Sheet sẽ bị thay thế khi tải xong. Các máy khác sẽ phải nhập mật khẩu mới này để tham gia lại.")
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("Nếu quên mật khẩu, ứng dụng không khôi phục lại được nhưng dữ liệu trên các máy vẫn được giữ nguyên.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                VStack(alignment: .leading, spacing: 12) {
                    SecureField("Mật khẩu mới (ít nhất \(minimumPasswordLength) ký tự)", text: $password,
                                prompt: Text("Mật khẩu mới (ít nhất \(minimumPasswordLength) ký tự)").foregroundColor(LedgerColors.secondaryText))
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .password)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            focusedField = .confirm
                        }

                    SecureField("Nhập lại mật khẩu", text: $confirmPassword,
                                prompt: Text("Nhập lại mật khẩu").foregroundColor(LedgerColors.secondaryText))
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .confirm)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .onSubmit {
                            if canSubmit {
                                confirmingTakeOver = true
                            }
                        }

                    if let validationError {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: "exclamationmark.circle")
                                .symbolVariant(.none)
                                .frame(width: iconSize)
                                .accessibilityHidden(true)
                            Text(verbatim: validationError)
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
                    guard canSubmit else { return }
                    confirmingTakeOver = true
                } label: {
                    Text("Dùng dữ liệu của máy này")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            canSubmit ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                .disabled(!canSubmit)
                .confirmationDialog(
                    "Dùng dữ liệu của máy này cho mọi máy?",
                    isPresented: $confirmingTakeOver,
                    titleVisibility: .visible
                ) {
                    Button("Dùng dữ liệu của máy này", role: .destructive) {
                        guard !isDemo, canSubmit else { return }
                        let chosen = password
                        onConfirm(chosen)
                        dismiss()
                    }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text("Dữ liệu đồng bộ trên Google Sheet sẽ được thay bằng dữ liệu của máy này. Các máy khác cần nhập mật khẩu mới để tham gia lại.")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 16, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .navigationTitle("Phiên đồng bộ mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled(!password.isEmpty || !confirmPassword.isEmpty)
        .onDisappear {
            password = ""
            confirmPassword = ""
            focusedField = nil
        }
    }
}
