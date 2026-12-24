import CashCore
import SwiftUI

/// Bare outline SF Symbol without a background tile.
struct IconTile: View {
    let symbol: String
    let size: CGFloat
    var tint: Color = .primary
    var isSelected = false

    var body: some View {
        Image(systemName: symbol)
            .symbolVariant(.none)
            .font(.system(size: size * 0.62, weight: isSelected ? .medium : .regular))
            .foregroundStyle(isSelected ? LedgerColors.accent : tint)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Category icon paired with its caption beside or below
/// (or standalone inside rows).
struct CategoryIcon: View {
    enum CaptionPlacement {
        case below
        case beside
        case none
    }

    let categoryID: String?
    let symbol: String
    let caption: String?
    let placement: CaptionPlacement
    let size: CGFloat
    let isSelected: Bool
    let captionFont: Font?
    let captionColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        categoryID: String?,
        symbol: String? = nil,
        caption: String? = nil,
        placement: CaptionPlacement = .beside,
        size: CGFloat = 24,
        isSelected: Bool = false,
        captionFont: Font? = nil,
        captionColor: Color = .primary
    ) {
        self.categoryID = categoryID
        self.symbol = Self.resolvedSymbol(for: categoryID, explicit: symbol)
        self.caption = caption
        self.placement = placement
        self.size = size
        self.isSelected = isSelected
        self.captionFont = captionFont
        self.captionColor = captionColor
    }

    var body: some View {
        switch placement {
        case .below:
            VStack(spacing: 4) {
                IconTile(
                    symbol: symbol,
                    size: size,
                    tint: isSelected ? LedgerColors.accent : LedgerColors.secondaryText,
                    isSelected: isSelected
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)

                if let caption {
                    Text(verbatim: caption)
                        .font(isSelected ? AppFont.captionStrong : (captionFont ?? AppFont.caption))
                        .foregroundStyle(isSelected ? LedgerColors.accent : LedgerColors.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.center)
                }
            }
        case .beside:
            HStack(spacing: 10) {
                IconTile(
                    symbol: symbol,
                    size: size,
                    tint: isSelected ? LedgerColors.accent : captionColor,
                    isSelected: isSelected
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)

                if let caption {
                    Text(verbatim: caption)
                        .font(captionFont ?? (isSelected ? AppFont.strong : AppFont.rowTitle))
                        .foregroundStyle(isSelected ? LedgerColors.accent : captionColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .none:
            IconTile(
                symbol: symbol,
                size: size,
                tint: isSelected ? LedgerColors.accent : .primary,
                isSelected: isSelected
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
        }
    }

    private static let builtInSymbols: [String: String] = Dictionary(
        uniqueKeysWithValues: Categories.builtIn.map { ($0.id, $0.symbol) }
    )

    static func colorIndex(for categoryID: String) -> Int {
        categoryID.utf8.reduce(0) { ($0 + Int($1)) % LedgerColors.noteCount }
    }

    static func barColor(for categoryID: String?) -> Color {
        guard let categoryID else { return LedgerColors.categoryNeutralBar }
        return LedgerColors.categoryBar(colorIndex(for: categoryID))
    }

    static func resolvedSymbol(for categoryID: String?, explicit: String? = nil) -> String {
        if let categoryID, let builtIn = builtInSymbols[categoryID] {
            return builtIn
        }
        if let explicit, !explicit.isEmpty {
            return explicit
        }
        return categoryID == nil ? "ellipsis" : "tag"
    }
}
