import CashCore
import Foundation
import SwiftData
import SwiftUI

struct NoticePageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var size
    let notices: [ScreenReading.Notice]
    @State private var page: [ScreenNotice] = []
    @State private var selected = Set<String>()
    @State private var error: String?

    private var hasBankRows: Bool { page.contains { $0.state == .bank || ($0.held && selected.contains($0.id)) } }
    private var count: Int { page.filter { !$0.held && selected.contains($0.id) }.count }

    var body: some View {
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        NavigationStack {
            List {
                if notices.isEmpty {
                    Text("Không đọc được giao dịch nào. Hãy chọn ảnh có đủ thời gian và nội dung thông báo.")
                        .font(AppFont.body)
                        .listRowSeparator(.hidden)
                        .listRowBackground(LedgerColors.canvas)
                } else {
                    Text("Đã chọn \(count) giao dịch")
                        .font(AppFont.sectionHeading)
                        .listRowSeparator(.hidden)
                        .listRowBackground(LedgerColors.canvas)
                    ForEach(page) { item in
                        if item.selectable {
                            Button {
                                if !selected.insert(item.id).inserted { selected.remove(item.id) }
                            } label: {
                                row(item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(selected.contains(item.id) ? "Đã chọn" : "Chưa chọn")
                        } else {
                            row(item)
                        }
                    }
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowBackground(LedgerColors.canvas)
                    if hasBankRows {
                        Text("Thông báo đã tính theo Techcombank sẽ được lưu cùng lúc, không cộng hoặc trừ tiền lần nữa.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .listRowSeparator(.hidden)
                            .listRowBackground(LedgerColors.canvas)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .safeAreaInset(edge: .bottom) {
                if !page.isEmpty {
                    Button { save() } label: {
                        Text(count == 0 && hasBankRows ? "Lưu thông báo" : "Thêm \(count) giao dịch")
                            .font(AppFont.strong)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(selected.isEmpty && !hasBankRows)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    // Rows scroll under the bar.
                    .background(LedgerColors.canvas)
                    .overlay(alignment: .top) { LedgerColors.separator.frame(height: 0.5) }
                }
            }
            .navigationTitle("Thông báo MoMo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
            }
        }
        .holdsSync()
        .opacity(covered ? 0 : 1)
        .accessibilityHidden(covered)
        .disabled(covered)
        .onAppear { if page.isEmpty && !notices.isEmpty { load() } }
        .alert("Chưa lưu giao dịch", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("Đóng", role: .cancel) { if page.isEmpty { dismiss() } }
        } message: {
            Text(error ?? "")
        }
    }

    private func row(_ item: ScreenNotice) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        let date = item.notice.date.map { LedgerFormat.detailDateTime($0, calendar: LedgerFormat.calendar) }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon(item))
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                layout {
                    let name = LedgerFormat.displayNote(item.memo ?? item.notice.title)
                    Text(name).font(AppFont.rowTitle)
                        .accessibilityLabel(LedgerFormat.spoken(name))
                    if let amount = item.amount, let direction = item.direction {
                        if !size.isAccessibilitySize { Spacer() }
                        let value = LedgerFormat.signedAmount(amount, direction: direction, masked: false)
                        let label = direction == .incoming ? "Tiền vào" : "Tiền ra"
                        Text(value).font(AppFont.strong).monospacedDigit()
                            .fixedSize(horizontal: !size.isAccessibilitySize, vertical: false)
                            .accessibilityLabel("\(label), \(LedgerFormat.spoken(value))")
                    }
                }
                Text(date ?? "Không rõ thời gian").font(AppFont.label).foregroundStyle(LedgerColors.secondaryText)
                if item.held { Text("Đã tính theo Techcombank").font(AppFont.labelStrong) }
                switch item.state {
                case .existing: Text("Đã có").font(AppFont.labelStrong)
                case .possible: Text("Có thể đã có").font(AppFont.labelStrong)
                case .unreadable: Text("Không đọc được").font(AppFont.labelStrong)
                case .add, .bank: EmptyView()
                }
            }
        }
        .foregroundStyle(item.selectable ? Color.primary : LedgerColors.secondaryText)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Only a row that can be tapped shows a circle to tick.
    private func icon(_ item: ScreenNotice) -> String {
        switch item.state {
        case .add, .possible: return selected.contains(item.id) ? "checkmark.circle" : "circle"
        case .existing: return "checkmark"
        case .bank: return "arrow.left.arrow.right"
        case .unreadable: return "exclamationmark.circle"
        }
    }

    private func load() {
        do {
            page = try NoticeStore.preview(notices, in: context)
            selected = Set(page.filter { $0.state == .add }.map(\.id))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        do {
            try NoticeStore.record(page, selected: selected, in: context)
            dismiss()
        } catch NoticeError.pageChanged {
            self.error = NoticeError.pageChanged.localizedDescription
            load()
            selected.removeAll()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
