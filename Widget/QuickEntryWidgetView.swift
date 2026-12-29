import CashCore
import SwiftUI
import WidgetKit

struct QuickEntryWidgetView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(spacing: 0) {
            row(QuickEntryLink.items.prefix(4))
            row(QuickEntryLink.items.suffix(4))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func row(_ items: ArraySlice<QuickEntryLink>) -> some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                Link(destination: item.url) {
                    VStack(spacing: 4) {
                        icon(item)
                            .frame(height: 29)
                        Text(item.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(label(for: item)))
            }
        }
    }

    private func label(for item: QuickEntryLink) -> String {
        if item.direction == .incoming { return "Ghi khoản thu nhập" }
        if item.categoryID == nil { return "Nhập giao dịch khác, mở biểu mẫu trống" }
        return "Nhập chi tiêu, " + item.name
    }

    @ViewBuilder
    private func icon(_ item: QuickEntryLink) -> some View {
        let image = Image(systemName: item.symbol)
        if item.direction == .incoming {
            image
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(moneyIn)
                .widgetAccentable()
        } else if item.categoryID == nil {
            if renderingMode == .fullColor {
                image.symbolRenderingMode(.palette)
                    .foregroundStyle(.white, addButton)
                    .font(.system(size: 28))
            } else {
                // A monochrome plus is cut out of the circle even when both layers would be tinted alike.
                image.symbolRenderingMode(.monochrome)
                    .font(.system(size: 28))
                    .widgetAccentable()
            }
        } else {
            image.symbolVariant(.none).font(.system(size: 22))
        }
    }

    // Match the app without bundling its asset catalog and app icon in the extension.
    private var moneyIn: Color {
        scheme == .dark
            ? Color(red: 76/255, green: 195/255, blue: 138/255)
            : Color(red: 21/255, green: 122/255, blue: 69/255)
    }

    private var addButton: Color {
        scheme == .dark
            ? Color(red: 91/255, green: 118/255, blue: 129/255)
            : Color(red: 71/255, green: 97/255, blue: 107/255)
    }
}
