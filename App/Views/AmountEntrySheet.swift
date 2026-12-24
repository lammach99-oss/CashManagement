import CashCore
import SwiftData
import SwiftUI

struct AmountSheetTarget: Identifiable {
    let id: PersistentIdentifier
    let asset: AssetSnapshot
    let prefill: String?

    init(asset: AssetSnapshot, prefill: String? = nil) {
        self.id = asset.id
        self.asset = asset
        self.prefill = prefill
    }
}

struct AmountEntrySheet: View {
    @Environment(\.dismiss) private var dismiss

    let latest: AssetSnapshot?
    let onSave: @MainActor (PersistentIdentifier, Int64, EntryMode) throws -> Void
    let onRename: @MainActor (PersistentIdentifier, String) throws -> AssetSnapshot
    let onDelete: @MainActor (PersistentIdentifier) throws -> Void

    @State private var asset: AssetSnapshot
    @State private var mode: EntryMode = .set
    @State private var entry: AmountEntry
    @State private var showingRenameAlert = false
    @State private var renameText = ""
    @State private var showingDeleteConfirm = false
    @State private var errorMessage: String?

    init(
        target: AmountSheetTarget,
        latest: AssetSnapshot?,
        onSave: @escaping @MainActor (PersistentIdentifier, Int64, EntryMode) throws -> Void,
        onRename: @escaping @MainActor (PersistentIdentifier, String) throws -> AssetSnapshot,
        onDelete: @escaping @MainActor (PersistentIdentifier) throws -> Void
    ) {
        self.latest = latest
        self.onSave = onSave
        self.onRename = onRename
        self.onDelete = onDelete
        _asset = State(initialValue: target.asset)

        var initialEntry = AmountEntry()
        if let prefill = target.prefill {
            for character in prefill {
                initialEntry.append(String(character))
            }
        }
        _entry = State(initialValue: initialEntry)
    }

    private var currentAmount: Int64 {
        asset.updatedAt != nil ? asset.amount : 0
    }

    private var computedResult: Int64? {
        guard let typed = entry.value else { return nil }
        return Portfolio.result(current: currentAmount, entry: typed, mode: mode)
    }

    private var validationError: String? {
        guard let typed = entry.value, computedResult == nil else { return nil }
        return mode == .subtract && typed > currentAmount
            ? "Không thể bớt nhiều hơn số đang có."
            : "Số tiền quá lớn."
    }

    private var canSave: Bool {
        entry.value != nil && computedResult != nil
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        AmountNoteCard(
                            asset: asset,
                            mode: mode,
                            typedAmount: entry.value,
                            currentAmount: currentAmount,
                            computedResult: computedResult,
                            validationError: validationError
                        )

                        EntryModeSegmentedControl(selection: mode) { newMode in
                            guard newMode != mode else { return }
                            mode = newMode
                            entry = AmountEntry()
                        }

                        if asset.isAutomatic {
                            Text("Số này sẽ được thay khi có thông báo Techcombank mới.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)

                VStack(spacing: 12) {
                    AmountKeypad(
                        onKey: { key in entry.append(key) },
                        onDelete: { entry.deleteLast() }
                    )

                    saveButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Cập nhật số tiền")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            renameText = asset.name
                            showingRenameAlert = true
                        } label: {
                            Label("Đổi tên", systemImage: "pencil")
                        }

                        if !asset.isAutomatic {
                            Button(role: .destructive) {
                                showingDeleteConfirm = true
                            } label: {
                                Label("Xóa danh mục", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Tùy chọn danh mục")
                }
            }
            .alert("Đổi tên danh mục", isPresented: $showingRenameAlert) {
                TextField("Tên danh mục", text: $renameText)
                Button("Đổi tên") {
                    handleRename()
                }
                Button("Hủy", role: .cancel) {}
            }
            .confirmationDialog(
                "Xóa \u{201C}\(asset.name)\u{201D}?",
                isPresented: $showingDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Xóa danh mục", role: .destructive) {
                    handleDelete()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Số tiền của danh mục này sẽ bị xóa khỏi iPhone.")
            }
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: latest) { _, updated in
            if let updated { asset = updated }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var saveButton: some View {
        Button {
            handleSave()
        } label: {
            Text("Lưu")
                .font(.headline)
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!canSave)
    }

    @MainActor
    private func handleSave() {
        guard canSave, let typed = entry.value else { return }
        do {
            try onSave(asset.id, typed, mode)
            dismiss()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func handleRename() {
        let candidate = renameText
        do {
            asset = try onRename(asset.id, candidate)
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func handleDelete() {
        do {
            try onDelete(asset.id)
            dismiss()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func presentError(_ message: String) {
        Task { @MainActor in
            errorMessage = message
        }
    }
}

private struct AmountNoteCard: View {
    let asset: AssetSnapshot
    let mode: EntryMode
    let typedAmount: Int64?
    let currentAmount: Int64
    let computedResult: Int64?
    let validationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: asset.name)
                .font(.headline)
                .foregroundStyle(LedgerColors.onNote)
                .fixedSize(horizontal: false, vertical: true)

            amountDisplay
                .padding(.top, 26)

            footerDisplay
                .padding(.top, 6)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .background {
            ZStack {
                LedgerColors.note(asset.colorIndex)
                GuillochePattern(colorIndex: asset.colorIndex)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var amountDisplay: some View {
        if let typedAmount {
            AmountText(value: LedgerFormat.entryAmount(typedAmount, mode: mode))
                .font(WalletTypography.amount(.largeTitle))
                .foregroundStyle(LedgerColors.onNote)
        } else {
            AmountText(value: LedgerFormat.unsignedAmount(currentAmount))
                .font(WalletTypography.amount(.largeTitle))
                .foregroundStyle(LedgerColors.onNote.opacity(0.62))
        }
    }

    @ViewBuilder
    private var footerDisplay: some View {
        if let validationError {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .accessibilityHidden(true)
                Text(validationError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(LedgerColors.onNote)
        } else if let computedResult, mode != .set {
            Text(verbatim: "Sau khi lưu: \(LedgerFormat.unsignedAmount(computedResult))")
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(verbatim: asset.updatedAt != nil
                 ? "Trước đó \(LedgerFormat.unsignedAmount(asset.amount))"
                 : "Chưa nhập")
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EntryModeSegmentedControl: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let selection: EntryMode
    let onSelect: (EntryMode) -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 4) {
                    buttons
                }
            } else {
                HStack(spacing: 4) {
                    buttons
                }
            }
        }
        .padding(4)
        .background(
            LedgerColors.segmentTrack,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    @ViewBuilder
    private var buttons: some View {
        ForEach(EntryMode.allCases, id: \.self) { mode in
            let isSelected = selection == mode
            Button {
                onSelect(mode)
            } label: {
                Text(Self.title(for: mode))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(LedgerColors.accent)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    private static func title(for mode: EntryMode) -> String {
        switch mode {
        case .set: return "Đặt số mới"
        case .add: return "Thêm"
        case .subtract: return "Bớt"
        }
    }
}

private struct AmountKeypad: View {
    let onKey: (String) -> Void
    let onDelete: () -> Void

    private static let digitRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"]
    ]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Self.digitRows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        KeypadKeyButton(label: key, voiceOverLabel: key) {
                            onKey(key)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                KeypadKeyButton(label: "000", voiceOverLabel: "Ba số không") {
                    onKey("000")
                }

                KeypadKeyButton(label: "0", voiceOverLabel: "0") {
                    onKey("0")
                }

                Button(action: onDelete) {
                    Image(systemName: "delete.left")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
                        .background(
                            LedgerColors.surface,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
                .accessibilityLabel("Xóa chữ số")
            }
        }
    }
}

private struct KeypadKeyButton: View {
    let label: String
    let voiceOverLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(.title2.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .accessibilityLabel(voiceOverLabel)
    }
}
