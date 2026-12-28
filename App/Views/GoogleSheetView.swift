import SwiftUI
import UIKit

struct GoogleSheetView: View {
    @ScaledMetric(relativeTo: .callout) private var iconSize: CGFloat = 24
    var embedded: Bool = false
    var onOpenDeviceSync: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var connectionCode = ""
    @State private var isConnecting = false
    @State private var connectError: String?
    @State private var showingRestore = false
    @State private var showingDeviceSync = false
    @State private var confirmingDisconnect = false
    @State private var disconnectError: String?
    @State private var referenceNow = Date()

    private var sheetSync: SheetSync { SheetSync.shared }
    private var deviceSync: DeviceSync { DeviceSync.shared }

    private static let steps: [String] = [
        "Trên máy tính, tạo bảng tính Google riêng tư. Vào Tiện ích mở rộng → Apps Script, thay nội dung tệp bằng toàn bộ Code.gs, lưu rồi tải lại bảng tính.",
        "Trong Apps Script, chọn Triển khai → Tùy chọn triển khai mới → Chọn loại → Ứng dụng web. Chọn “Thực thi với tư cách: Tôi” và “Người có quyền truy cập: Bất kỳ ai”.",
        "Bấm Triển khai, chọn tài khoản và cấp quyền. Sao chép URL ứng dụng web kết thúc bằng /exec.",
        "Trong bảng tính, chọn Sổ giao dịch → Kết nối iPhone, dán URL và xác nhận.",
        "Trên máy này, mở cùng bảng tính. Sao chép cả ô A2 ở trang Kết nối iPhone rồi dán vào đây."
    ]

    private var isConnected: Bool {
        sheetSync.status != .disconnected && !isConnecting
    }

    private var canConnect: Bool {
        !connectionCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isConnecting
    }

    private var hasDisconnectError: Binding<Bool> {
        Binding(
            get: { disconnectError != nil },
            set: { if !$0 { disconnectError = nil } }
        )
    }

    private var syncBlocksWriting: Bool {
        deviceSync.historyFound && !deviceSync.isOn
    }

    private var syncNeedsRejoin: Bool {
        deviceSync.isOn && deviceSync.state == .joinAgain
    }

    private var syncNoticeMessage: String? {
        if syncBlocksWriting {
            if case .failed(let message) = sheetSync.status {
                return message
            }
            return SheetSyncError.syncOn.localizedDescription
        }
        if syncNeedsRejoin {
            if case .failed(let message) = sheetSync.status {
                return message
            }
            return SheetSyncError.epoch.localizedDescription
        }
        return nil
    }

    var body: some View {
        if embedded {
            sheetListContent
        } else {
            NavigationStack {
                sheetListContent
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") {
                                dismiss()
                            }
                        }
                    }
                    .navigationDestination(isPresented: $showingDeviceSync) {
                        DeviceSyncView(
                            embedded: true,
                            onOpenGoogleSheet: {
                                showingDeviceSync = false
                            }
                        )
                    }
            }
        }
    }

    private var sheetListContent: some View {
        List {
            if isConnected {
                connectedContent
            } else {
                disconnectedContent
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .navigationTitle("Google Sheet")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingRestore) {
            BackupRestoreSheet(isSheetConnected: true)
        }
        .alert("Lỗi dữ liệu", isPresented: hasDisconnectError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(disconnectError ?? "")
        }
        .onLedgerRefresh {
            referenceNow = Date()
        }
    }

    @ViewBuilder
    private var disconnectedContent: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Mỗi khi có thay đổi, ứng dụng ghi vào năm trang Giao dịch, Báo cáo, Tài sản, Vàng và Tín dụng trong file của bạn. Các trang khác trong file được giữ nguyên.")
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Gửi đi: ngày giờ, nguồn, số tiền, danh mục, nội dung giao dịch, số tiền từng tài sản (gồm số dư Techcombank), các giao dịch mua bán vàng và các khoản tín dụng (tên, số tiền, hạn mức, hạn trả). Các trang này không có số tài khoản và thông báo gốc. Khi bật Đồng bộ thiết bị, dữ liệu của ứng dụng gồm cả thông báo gốc được mã hóa rồi lưu trong một trang ẩn.")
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
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                GuideStepRow(number: index + 1, text: step)
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
            }
        } header: {
            Text("Cách kết nối")
                .font(AppFont.sectionHeading)
                .foregroundStyle(LedgerColors.accent)
                .textCase(nil)
        }

        Section {
            VStack(alignment: .leading, spacing: 10) {
                codeInputRow

                if let connectError {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .frame(width: iconSize)
                            .accessibilityHidden(true)
                        Text(connectError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                }
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerColors.canvas)

            Button {
                handleConnect()
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .tint(LedgerColors.onAccent)
                    }
                    Text(isConnecting ? "Đang kết nối…" : "Kết nối")
                        .font(AppFont.strong)
                }
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    canConnect ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
            .disabled(!canConnect)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 16, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    @ViewBuilder
    private var codeInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                codeField
                pasteButton
            }
        } else {
            HStack(spacing: 10) {
                codeField
                pasteButton
            }
        }
    }

    private var codeField: some View {
        SecureField("Mã kết nối", text: $connectionCode,
                    prompt: Text("Mã kết nối").foregroundColor(LedgerColors.secondaryText))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .disabled(isConnecting)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .onSubmit {
                handleConnect()
            }
    }

    private var pasteButton: some View {
        Button {
            guard let pasted = UIPasteboard.general.string,
                  !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                connectError = "Bộ nhớ tạm chưa có văn bản để dán."
                return
            }
            connectionCode = pasted
            connectError = nil
        } label: {
            Text("Dán")
                .font(AppFont.labelStrong)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(
                    LedgerColors.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(isConnecting)
    }

    @ViewBuilder
    private var connectedContent: some View {
        let calendar = LedgerFormat.calendar

        Section {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "tablecells", size: iconSize)

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: sheetSync.spreadsheetName ?? "Google Sheet")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if deviceSync.message?.isEmpty == false {
                        Text("Có thay đổi cần kiểm tra")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.attention)
                    } else if let lastSuccess = deviceSync.lastSuccess ?? sheetSync.lastSuccess {
                        Text(verbatim: "Đồng bộ lần cuối \(LedgerFormat.lastSyncDateTime(lastSuccess, now: referenceNow, calendar: calendar))")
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

            if !sheetSync.waitingForRestore {
                if let syncNoticeMessage {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .foregroundStyle(syncNeedsRejoin ? LedgerColors.attention : LedgerColors.moneyOut)
                            .frame(width: iconSize)
                            .accessibilityHidden(true)
                        Text(verbatim: syncNoticeMessage)
                            .font(AppFont.body)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                } else {
                    statusRow
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }
            }
        }

        if sheetSync.waitingForRestore {
            WaitingForRestoreSection { showingRestore = true }
        } else if syncNoticeMessage != nil {
            Section {
                Button {
                    openDeviceSync()
                } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "arrow.triangle.2.circlepath", size: iconSize)
                        Text("Mở Đồng bộ thiết bị")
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
        } else {
            Section {
                Button {
                    Task { @MainActor in
                        await sheetSync.sync()
                        referenceNow = Date()
                    }
                } label: {
                    HStack(spacing: 12) {
                        IconTile(
                            symbol: "arrow.triangle.2.circlepath",
                            size: iconSize,
                            tint: sheetSync.status == .syncing ? LedgerColors.secondaryText : .primary
                        )
                        Text("Đồng bộ ngay")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(sheetSync.status == .syncing ? LedgerColors.secondaryText : .primary)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(sheetSync.status == .syncing)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        }

        Section {
            Button(role: .destructive) {
                confirmingDisconnect = true
            } label: {
                Text("Ngắt kết nối")
                    .font(AppFont.rowTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .disabled(sheetSync.status == .syncing)
            .confirmationDialog(
                "Ngắt kết nối Google Sheet?",
                isPresented: $confirmingDisconnect,
                titleVisibility: .visible
            ) {
                Button("Ngắt kết nối", role: .destructive) {
                    handleDisconnect()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text(deviceSync.isOn
                     ? "Đồng bộ thiết bị trên máy này cũng sẽ tắt. Dữ liệu đã ghi trong Google Sheet vẫn được giữ."
                     : "Dữ liệu đã ghi trong Google Sheet vẫn được giữ.")
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch sheetSync.status {
        case .syncing:
            HStack(spacing: 12) {
                ProgressView()
                    .frame(width: iconSize)
                Text("Đang đồng bộ…")
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

        case .idle:
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle")
                    .symbolVariant(.none)
                    .foregroundStyle(LedgerColors.moneyIn)
                    .frame(width: iconSize)
                    .accessibilityHidden(true)
                Text("Đã đồng bộ")
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

        case .failed(let message):
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .symbolVariant(.none)
                    .foregroundStyle(LedgerColors.moneyOut)
                    .frame(width: iconSize)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

        case .disconnected:
            EmptyView()
        }
    }

    @MainActor
    private func handleConnect() {
        let code = connectionCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isConnecting else { return }
        connectError = nil
        isConnecting = true
        Task { @MainActor in
            defer { isConnecting = false }
            do {
                try await sheetSync.connect(code: code)
                connectionCode = ""
                connectError = nil
                referenceNow = Date()
                if deviceSync.historyFound && !deviceSync.isOn {
                    openDeviceSync()
                }
            } catch {
                if deviceSync.historyFound && !deviceSync.isOn && sheetSync.status != .disconnected {
                    connectionCode = ""
                    connectError = nil
                    referenceNow = Date()
                    openDeviceSync()
                } else {
                    connectError = error.localizedDescription
                }
            }
        }
    }

    private func openDeviceSync() {
        if let onOpenDeviceSync {
            onOpenDeviceSync()
        } else {
            showingDeviceSync = true
        }
    }

    @MainActor
    private func handleDisconnect() {
        do {
            try sheetSync.disconnect()
            connectError = nil
        } catch {
            disconnectError = error.localizedDescription
        }
    }
}

struct WaitingForRestoreSection: View {
    let restore: () -> Void
    @State private var confirming = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            Text("Google Sheet này đã có dữ liệu. Ứng dụng chỉ đọc và chưa ghi gì lên đó. Nếu chưa từng bật sao lưu, sẽ không có bản nào để khôi phục.")
                .font(AppFont.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

            Button {
                restore()
            } label: {
                Text("Khôi phục bản sao lưu")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            Button(role: .destructive) {
                confirming = true
            } label: {
                Text("Bắt đầu mới, không khôi phục")
                    .font(AppFont.rowTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .confirmationDialog("Bắt đầu mới, không khôi phục?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Bắt đầu mới, không khôi phục", role: .destructive) {
                    Task { @MainActor in
                        do { try await SheetSync.shared.startFresh() }
                        catch { errorMessage = error.localizedDescription }
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Các khoản cho vay, khoản nợ và tài sản trên Google Sheet sẽ bị thay thế bằng dữ liệu trên máy này.")
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
            }
        }
        .disabled(BackupStore.shared.isWorking)
    }
}
