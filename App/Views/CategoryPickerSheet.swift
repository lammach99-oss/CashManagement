import CashCore
import SwiftData
import SwiftUI

struct CategoryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let direction: Direction
    let selectedID: String?
    let onSelect: @MainActor (String?) -> Void

    @State private var categories: [SpendingCategory] = []
    @State private var showingAddAlert = false
    @State private var newCategoryName = ""
    @State private var pendingDeletion: SpendingCategory? = nil
    @State private var errorMessage: String? = nil

    init(
        direction: Direction,
        selectedID: String?,
        onSelect: @escaping @MainActor (String?) -> Void
    ) {
        self.direction = direction
        self.selectedID = selectedID
        self.onSelect = onSelect
    }

    private static let builtInIDs = Set(Categories.builtIn.map(\.id))

    private var hasDeletion: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tag.slash")
                                .font(AppFont.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                                .accessibilityHidden(true)

                            Text("Chưa phân loại")
                                .font(AppFont.body)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if selectedID == nil {
                                Image(systemName: "checkmark")
                                    .font(AppFont.labelStrong)
                                    .foregroundStyle(LedgerColors.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedID == nil ? .isSelected : [])
                }
                .listRowBackground(LedgerColors.surface)

                Section {
                    ForEach(categories) { category in
                        let isSelected = selectedID == category.id
                        let isCustom = !Self.builtInIDs.contains(category.id)
                        Button {
                            onSelect(category.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: category.symbol)
                                    .font(AppFont.body)
                                    .foregroundStyle(LedgerColors.accent)
                                    .frame(width: 24)
                                    .accessibilityHidden(true)

                                Text(verbatim: category.name)
                                    .font(AppFont.body)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(AppFont.labelStrong)
                                        .foregroundStyle(LedgerColors.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(category.name)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if isCustom {
                                Button("Xóa") {
                                    pendingDeletion = category
                                }
                                .tint(LedgerColors.destructive)
                            }
                        }
                    }
                }
                .listRowBackground(LedgerColors.surface)

                Section {
                    Button {
                        newCategoryName = ""
                        showingAddAlert = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(AppFont.body)
                                .foregroundStyle(LedgerColors.accent)
                                .accessibilityHidden(true)
                            Text("Thêm danh mục")
                                .font(AppFont.strong)
                                .foregroundStyle(LedgerColors.accent)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(LedgerColors.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .navigationTitle("Chọn danh mục")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .alert("Thêm danh mục", isPresented: $showingAddAlert) {
                TextField("Tên danh mục", text: $newCategoryName)
                Button("Thêm") {
                    addCategory()
                }
                Button("Hủy", role: .cancel) {}
            }
            .confirmationDialog(
                "Xóa danh mục này?",
                isPresented: hasDeletion,
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { target in
                Button("Xóa danh mục", role: .destructive) {
                    deleteCategory(target)
                }
                Button("Hủy", role: .cancel) {}
            } message: { target in
                Text("Các giao dịch thuộc \u{201C}\(target.name)\u{201D} sẽ chuyển về Chưa phân loại.")
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear {
            reload()
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func reload() {
        do {
            categories = try EntryStore.categories(direction, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func addCategory() {
        do {
            let created = try EntryStore.addCategory(name: newCategoryName, direction: direction, in: context)
            reload()
            onSelect(created.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteCategory(_ category: SpendingCategory) {
        do {
            try EntryStore.deleteCategory(id: category.id, in: context)
            reload()
            if selectedID == category.id {
                onSelect(nil)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
