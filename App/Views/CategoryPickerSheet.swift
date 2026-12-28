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

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    onSelect(nil)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        CategoryIcon(
                            categoryID: nil,
                            caption: "Chưa phân loại",
                            placement: .beside,
                            size: 24,
                            isSelected: selectedID == nil,
                            captionFont: selectedID == nil ? AppFont.strong : AppFont.rowTitle,
                            captionColor: selectedID == nil ? LedgerColors.accent : LedgerColors.secondaryText
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if selectedID == nil {
                            Image(systemName: "checkmark")
                                .font(AppFont.labelStrong)
                                .foregroundStyle(LedgerColors.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedID == nil ? .isSelected : [])
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                ForEach(categories) { category in
                    let isSelected = selectedID == category.id
                    let isCustom = !Self.builtInIDs.contains(category.id)
                    let isConfirmingDelete = Binding<Bool>(
                        get: { pendingDeletion?.id == category.id },
                        set: { if !$0 && pendingDeletion?.id == category.id { pendingDeletion = nil } }
                    )
                    Button {
                        onSelect(category.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            CategoryIcon(
                                categoryID: category.id,
                                symbol: category.symbol,
                                caption: category.name,
                                placement: .beside,
                                size: 24,
                                isSelected: isSelected,
                                captionFont: isSelected ? AppFont.strong : AppFont.rowTitle,
                                captionColor: isSelected ? LedgerColors.accent : .primary
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(AppFont.labelStrong)
                                    .foregroundStyle(LedgerColors.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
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
                    .confirmationDialog(
                        "Xóa danh mục này?",
                        isPresented: isConfirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Xóa danh mục", role: .destructive) {
                            deleteCategory(category)
                        }
                        Button("Hủy", role: .cancel) {}
                    } message: {
                        if isConfirmingDelete.wrappedValue {
                            Text(CategoryRuleStore.deletionMessage(for: category, in: context))
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }

                Button {
                    newCategoryName = ""
                    showingAddAlert = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus")
                            .symbolVariant(.none)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        Text("Thêm danh mục")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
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
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh { reload() }
        .holdsSync()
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
            if selectedID == category.id {
                onSelect(nil)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
