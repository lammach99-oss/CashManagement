import Combine
import SwiftUI
import UIKit

struct GoogleSheetView: View {
    var embedded: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var connectionCode = ""
    @State private var isConnecting = false
    @State private var connectError: String?
    @State private var showingRestore = false
    @State private var confirmingDisconnect = false
    @State private var disconnectError: String?
    @State private var referenceNow = Date()

    private var sheetSync: SheetSync { SheetSync.shared }

    private static let steps: [String] = [
        "Trên máy tính, mở file Google Sheet và dán script theo hướng dẫn trong README.",
        "Trong file, chọn menu Sổ giao dịch, rồi Kết nối iPhone.",
        "Mở file trên iPhone, sao chép mã ở trang Kết nối iPhone rồi dán vào đây."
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
        .navigationTitle("Google Sheet")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingRestore) {
            BackupRestoreSheet(isSheetConnected: true)
        }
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
            Text("Dữ liệu đã ghi trong Google Sheet vẫn được giữ.")
        }
        .alert("Lỗi dữ liệu", isPresented: hasDisconnectError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(disconnectError ?? "")
        }
        .onReceive(Publishers.Merge3(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
        ).receive(on: DispatchQueue.main)) { _ in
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

                Text("Gửi đi: ngày giờ, nguồn, số tiền, danh mục, nội dung giao dịch, số tiền từng tài sản (gồm số dư Techcombank), các giao dịch mua bán vàng và các khoản tín dụng (tên, số tiền, hạn mức, hạn trả). Không gửi số tài khoản của bạn và thông báo gốc.")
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
                .foregroundStyle(.primary)
                .textCase(nil)
        }

        Section {
            VStack(alignment: .leading, spacing: 10) {
                codeInputRow

                if let connectError {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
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
        SecureField("Mã kết nối", text: $connectionCode)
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
            if let pasted = UIPasteboard.general.string {
                connectionCode = pasted
                connectError = nil
            }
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
                IconTile(symbol: "tablecells", size: 24)

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: sheetSync.spreadsheetName ?? "Google Sheet")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let lastSuccess = sheetSync.lastSuccess {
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
                statusRow
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
            }
        }

        if sheetSync.waitingForRestore {
            WaitingForRestoreSection { showingRestore = true }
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
                            size: 24,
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
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch sheetSync.status {
        case .syncing:
            HStack(spacing: 10) {
                ProgressView()
                Text("Đang đồng bộ…")
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

        case .idle:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .symbolVariant(.none)
                    .foregroundStyle(LedgerColors.moneyIn)
                    .accessibilityHidden(true)
                Text("Đã đồng bộ")
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

        case .failed(let message):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .symbolVariant(.none)
                    .foregroundStyle(LedgerColors.moneyOut)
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
            } catch {
                connectError = error.localizedDescription
            }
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
                Text("Các khoản cho vay, khoản nợ và tài sản trên Google Sheet sẽ bị thay thế bằng dữ liệu trên iPhone này.")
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
