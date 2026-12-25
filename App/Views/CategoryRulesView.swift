import CashCore
import SwiftData
import SwiftUI

struct CategoryRulesView: View {
    @Environment(\.modelContext) private var context

    @State private var rules: [CategoryRule] = []
    @State private var categories: [String: SpendingCategory] = [:]
    @State private var pendingDeletion: CategoryRule?
    @State private var errorMessage: String?

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        Group {
            if rules.isEmpty {
                if errorMessage == nil {
                    emptyView
                } else {
                    LedgerColors.canvas.ignoresSafeArea()
                }
            } else {
                listView
            }
        }
        .navigationTitle("Danh mục tự xếp")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .holdsSync(while: pendingDeletion != nil)
        .onLedgerRefresh {
            reload()
        }
    }

    private var emptyView: some View {
        ContentUnavailableView {
            Text("Chưa có quy tắc tự xếp")
                .font(AppFont.heading)
                .foregroundStyle(.primary)
        } description: {
            Text("Khi bạn chọn danh mục cho thông báo ngân hàng, ứng dụng sẽ hỏi lưu quy tắc để tự xếp các giao dịch giống vậy về sau.")
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LedgerColors.canvas.ignoresSafeArea())
    }

    private var listView: some View {
        List {
            ForEach(rules, id: \.id) { rule in
                let isConfirmingDelete = Binding<Bool>(
                    get: { pendingDeletion?.id == rule.id },
                    set: { if !$0 && pendingDeletion?.id == rule.id { pendingDeletion = nil } }
                )
                CategoryRuleRow(
                    rule: rule,
                    category: categories[rule.categoryID]
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Xóa") {
                        pendingDeletion = rule
                    }
                    .tint(LedgerColors.destructive)
                }
                .confirmationDialog(
                    "Xóa quy tắc này?",
                    isPresented: isConfirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Xóa quy tắc", role: .destructive) {
                        handleDelete(rule)
                    }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text("Các giao dịch trước đó vẫn giữ nguyên danh mục đã chọn.")
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
    }

    @MainActor
    private func reload() {
        do {
            rules = try CategoryRuleStore.load(in: context)
            var loaded: [String: SpendingCategory] = [:]
            for category in try EntryStore.categories(.outgoing, in: context) {
                loaded[category.id] = category
            }
            for category in try EntryStore.categories(.incoming, in: context) {
                loaded[category.id] = category
            }
            categories = loaded
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleDelete(_ rule: CategoryRule) {
        do {
            try CategoryRuleStore.delete(id: rule.id, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CategoryRuleRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let rule: CategoryRule
    let category: SpendingCategory?

    private var wordsText: String {
        rule.words.sorted().joined(separator: ", ")
    }

    private var sourceName: String {
        BankSource(rawValue: rule.source)?.profile.name ?? rule.source
    }

    private var directionText: String {
        rule.direction == .incoming ? "Tiền vào" : "Tiền ra"
    }

    private var subtitleText: String {
        "\(sourceName), \(directionText)"
    }

    private var categoryName: String {
        category?.name ?? "Chưa phân loại"
    }

    private var voiceOverLabel: String {
        "\(wordsText), \(subtitleText), xếp vào \(categoryName)"
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: wordsText)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(verbatim: subtitleText)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    categoryLabel
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: wordsText)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(verbatim: subtitleText)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    categoryLabel
                        .layoutPriority(1)
                }
                .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverLabel)
    }

    private var categoryLabel: some View {
        CategoryIcon(
            categoryID: category?.id ?? rule.categoryID,
            symbol: category?.symbol,
            caption: categoryName,
            placement: .beside,
            size: 20,
            captionFont: AppFont.labelMedium,
            captionColor: .primary
        )
    }
}
