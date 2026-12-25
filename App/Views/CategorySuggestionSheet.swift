import CashCore
import SwiftData
import SwiftUI

struct CategorySuggestionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let suggestion: CategorySuggestion

    @State private var fillEarlier = false
    @State private var errorMessage: String?

    private var wordsText: String {
        suggestion.words.joined(separator: ", ")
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
                    VStack(alignment: .leading, spacing: 16) {
                        Text(verbatim: "Lần sau tự xếp vào \(suggestion.target.name)?")
                            .font(AppFont.heading)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Khi nội dung có các từ")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)

                            Text(verbatim: wordsText)
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)

                        if suggestion.earlierCount > 0 {
                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            Toggle(isOn: $fillEarlier) {
                                Text(verbatim: "Áp dụng cho \(suggestion.earlierCount) giao dịch trước chưa phân loại")
                                    .font(AppFont.body)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .tint(LedgerColors.switchOn)
                            .frame(minHeight: 44)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                }
                .readableColumn()
                .scrollBounceBehavior(.basedOnSize)

                VStack(spacing: 8) {
                    Button {
                        handleAccept()
                    } label: {
                        Text("Đồng ý")
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
                            .background(
                                LedgerColors.action,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))

                    Button {
                        dismiss()
                    } label: {
                        Text("Không")
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: ReadableColumn.maxWidth)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(suggestion.earlierCount > 0 ? 330 : 270), .large])
    }

    @MainActor
    private func handleAccept() {
        do {
            try CategoryRuleStore.accept(suggestion, fillEarlier: fillEarlier, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
