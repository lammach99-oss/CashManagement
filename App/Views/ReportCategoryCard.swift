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
    let period: ReportPeriod
}

struct ReportCategoryCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 24

    let rows: [ReportCategoryRow]
    let period: ReportPeriod
    let hasRefunds: Bool
    let periodTitle: String
    let start: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chi vào đâu")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let destination = ReportDestination.category(
                        ReportCategoryDrilldown(
                            categoryID: row.categoryID,
                            name: row.name,
                            periodTitle: periodTitle,
                            start: start,
                            period: period
                        )
                    )
                    NavigationLink(value: destination) {
                        rowContent(row, isFirst: index == 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(accessibilityLabel(for: row))
                    .accessibilityHint("Mở các giao dịch của danh mục này trong kỳ")

                    if index < rows.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : badgeSize + 12)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowContent(_ row: ReportCategoryRow, isFirst: Bool) -> some View {
        let baseShare = row.percent > 0 ? "\(row.percent)%" : (row.amount > 0 ? "<1%" : "0%")
        let basis = hasRefunds ? "chi tiêu trước hoàn tiền" : "chi tiêu"
        let shareText = isFirst ? "\(baseShare) \(basis)" : baseShare

        HStack(spacing: 8) {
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
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text(verbatim: shareText)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.secondaryText)

                    AmountText(value: LedgerFormat.displayPlainAmount(row.amount))
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    CategoryIcon(
                        categoryID: row.categoryID,
                        symbol: row.symbol,
                        placement: .none,
                        size: badgeSize
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.name)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(verbatim: shareText)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    AmountText(value: LedgerFormat.displayPlainAmount(row.amount))
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .layoutPriority(1)
                }
            }
            Image(systemName: "chevron.right")
                .font(AppFont.caption)
                .foregroundStyle(LedgerColors.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func accessibilityLabel(for row: ReportCategoryRow) -> String {
        let shareSpoken = row.percent > 0
            ? "\(row.percent) phần trăm"
            : (row.amount > 0 ? "dưới 1 phần trăm" : "0 phần trăm")
        return LedgerFormat.spoken("\(row.name), \(LedgerFormat.displayAmount(row.amount)), \(shareSpoken) \(hasRefunds ? "chi tiêu trước hoàn tiền" : "chi tiêu")")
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

    var body: some View {
        let figures = PeriodFigures(allSnapshots.map(\.ledgerItem), period: drilldown.period,
                                    start: drilldown.start, calendar: calendar)
        let category = figures.categories.first { $0.categoryID == drilldown.categoryID }
        let byID = Dictionary(uniqueKeysWithValues: allSnapshots.map { ($0.id, $0) })
        let items = (category?.ids ?? []).compactMap { byID[$0]?.ledgerItem }
        let groupedDays = Ledger.days(items, calendar: calendar)

        List {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: drilldown.periodTitle)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.displayAmount(category?.amount ?? 0), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(.primary)
                Text(verbatim: "\(items.count) giao dịch")
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            if groupedDays.isEmpty {
                Text("Không có giao dịch nào trong danh mục này.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
            } else {
                ForEach(groupedDays, id: \.day) { dayGroup in
                    Section {
                        ForEach(dayGroup.ids, id: \.self) { id in
                            if let snapshot = byID[id] {
                                NavigationLink(value: ReportDestination.transaction(snapshot)) {
                                    TransactionRow(snapshot: snapshot, calendar: calendar)
                                }
                                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                                .listRowSeparatorTint(LedgerColors.separator)
                                .listRowBackground(LedgerColors.canvas)
                            }
                        }
                    } header: {
                        Text(LedgerFormat.dayHeader(dayGroup.day, now: referenceNow, calendar: calendar))
                            .font(AppFont.sectionHeading)
                            .foregroundStyle(LedgerColors.accent)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .clearsBottomBar()
        .navigationTitle(drilldown.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
