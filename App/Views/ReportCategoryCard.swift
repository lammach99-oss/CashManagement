import CashCore
import SwiftData
import SwiftUI

struct ReportCategoryRow: Identifiable, Hashable {
    let categoryID: String?
    let name: String
    let symbol: String
    let amount: Int64
    let percent: Int

    var id: String {
        categoryID ?? "__uncategorized__"
    }
}

struct ReportCategoryDrilldown: Hashable {
    let categoryID: String?
    let name: String
    let periodTitle: String
    let start: Date
    let end: Date
}

struct ReportCategoryCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 32

    let rows: [ReportCategoryRow]
    let totalOutgoing: Int64
    let periodTitle: String
    let start: Date
    let end: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chi theo danh mục")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let destination = ReportDestination.category(
                        ReportCategoryDrilldown(
                            categoryID: row.categoryID,
                            name: row.name,
                            periodTitle: periodTitle,
                            start: start,
                            end: end
                        )
                    )
                    NavigationLink(value: destination) {
                        rowContent(row)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(accessibilityLabel(for: row))
                    .accessibilityHint("Mở các giao dịch của danh mục này trong kỳ")

                    if index < rows.count - 1 {
                        Divider()
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 16 : 16 + badgeSize + 12)
                    }
                }
            }
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
    }

    private func rowContent(_ row: ReportCategoryRow) -> some View {
        let ratio = proportion(for: row.amount)
        let shareText = row.percent > 0 ? "\(row.percent)%" : (row.amount > 0 ? "<1%" : "0%")
        let barColor = CategoryIcon.barColor(for: row.categoryID)

        return VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        CategoryIcon(
                            categoryID: row.categoryID,
                            symbol: row.symbol,
                            placement: .none,
                            size: badgeSize
                        )
                        Text(verbatim: row.name)
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(AppFont.labelStrong)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }

                    AmountText(value: LedgerFormat.displayAmount(row.amount))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(LedgerColors.moneyOut)

                    Text(verbatim: shareText)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    CategoryIcon(
                        categoryID: row.categoryID,
                        symbol: row.symbol,
                        placement: .none,
                        size: badgeSize
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: row.name)
                                .font(AppFont.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            AmountText(value: LedgerFormat.displayAmount(row.amount))
                                .font(AppFont.tableStrong)
                                .foregroundStyle(LedgerColors.moneyOut)
                                .layoutPriority(1)

                            Text(verbatim: shareText)
                                .font(AppFont.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 32, alignment: .trailing)
                        }

                        proportionalBar(ratio: ratio, color: barColor)
                    }

                    Image(systemName: "chevron.right")
                        .font(AppFont.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                proportionalBar(ratio: ratio, color: barColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func proportionalBar(ratio: CGFloat, color: Color) -> some View {
        GeometryReader { proxy in
            let fillWidth = max(ratio > 0 ? 4 : 0, proxy.size.width * ratio)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(color)
                    .frame(width: min(proxy.size.width, fillWidth))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    private func proportion(for amount: Int64) -> CGFloat {
        guard totalOutgoing > 0, amount > 0 else { return 0 }
        return min(1, max(0, CGFloat(amount) / CGFloat(totalOutgoing)))
    }

    private func accessibilityLabel(for row: ReportCategoryRow) -> String {
        let shareSpoken = row.percent > 0
            ? "\(row.percent) phần trăm"
            : (row.amount > 0 ? "dưới 1 phần trăm" : "0 phần trăm")
        return LedgerFormat.spoken("\(row.name), \(LedgerFormat.displayAmount(row.amount)), \(shareSpoken)")
    }
}

enum ReportDestination: Hashable {
    case transaction(NoticeSnapshot)
    case category(ReportCategoryDrilldown)
}

struct CategoryTransactionsView: View {
    let drilldown: ReportCategoryDrilldown
    let allSnapshots: [NoticeSnapshot]
    let referenceNow: Date
    let calendar: Calendar

    private var matchingSnapshots: [NoticeSnapshot] {
        allSnapshots.filter { snapshot in
            snapshot.isCounted
                && snapshot.direction == .outgoing
                && snapshot.receivedAt >= drilldown.start
                && snapshot.receivedAt < drilldown.end
                && snapshot.categoryID == drilldown.categoryID
        }
    }

    private var totalAmount: Int64 {
        Portfolio.total(matchingSnapshots.compactMap(\.amount))
    }

    var body: some View {
        let groupedDays = Ledger.days(matchingSnapshots.map(\.ledgerItem), calendar: calendar)
        let byID = Dictionary(uniqueKeysWithValues: matchingSnapshots.map { ($0.id, $0) })

        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: drilldown.periodTitle)
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    AmountText(value: LedgerFormat.displayAmount(totalAmount))
                        .font(AppFont.hero)
                        .foregroundStyle(LedgerColors.moneyOut)
                    Text(verbatim: "\(matchingSnapshots.count) giao dịch")
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(LedgerColors.surface)

            if groupedDays.isEmpty {
                Section {
                    Text("Không có giao dịch nào trong danh mục này.")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(groupedDays, id: \.day) { dayGroup in
                    Section {
                        ForEach(dayGroup.ids, id: \.self) { id in
                            if let snapshot = byID[id] {
                                NavigationLink(value: ReportDestination.transaction(snapshot)) {
                                    TransactionRow(snapshot: snapshot, calendar: calendar)
                                }
                            }
                        }
                        .listRowBackground(LedgerColors.surface)
                    } header: {
                        Text(LedgerFormat.dayHeader(dayGroup.day, now: referenceNow, calendar: calendar))
                            .font(AppFont.labelStrong)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(8)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .navigationTitle(drilldown.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
