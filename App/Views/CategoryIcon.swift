import CashCore
import SwiftUI

/// Single category icon component: white symbol on a filled rounded square from `LedgerColors.note`,
/// paired with its caption beside or below (or as a badge inside rows that show the caption beside it).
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
    let showsSelectionRing: Bool
    let captionFont: Font?
    let captionColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        categoryID: String?,
        symbol: String? = nil,
        caption: String? = nil,
        placement: CaptionPlacement = .beside,
        size: CGFloat = 32,
        isSelected: Bool = false,
        showsSelectionRing: Bool = false,
        captionFont: Font? = nil,
        captionColor: Color = .primary
    ) {
        self.categoryID = categoryID
        self.symbol = Self.resolvedSymbol(for: categoryID, explicit: symbol)
        self.caption = caption
        self.placement = placement
        self.size = size
        self.isSelected = isSelected
        self.showsSelectionRing = showsSelectionRing
        self.captionFont = captionFont
        self.captionColor = captionColor
    }

    private var fillColor: Color {
        Self.color(for: categoryID)
    }

    private var cornerRadius: CGFloat {
        (size * 0.28).rounded()
    }

    var body: some View {
        switch placement {
        case .below:
            VStack(spacing: 4) {
                if showsSelectionRing {
                    badgeWithRing
                } else {
                    badge
                }
                if let caption {
                    Text(verbatim: caption)
                        .font(captionFont ?? (isSelected ? AppFont.captionStrong : AppFont.caption))
                        .foregroundStyle(captionColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.center)
                }
            }
        case .beside:
            HStack(spacing: 10) {
                if showsSelectionRing {
                    badgeWithRing
                } else {
                    badge
                }
                if let caption {
                    Text(verbatim: caption)
                        .font(captionFont ?? (isSelected ? AppFont.captionStrong : AppFont.body))
                        .foregroundStyle(captionColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .none:
            badge
        }
    }

    private var badge: some View {
        Image(systemName: symbol)
            // Sized from the tile, not from Dynamic Type, so the symbol never outgrows it.
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(LedgerColors.onNote)
            .frame(width: size, height: size)
            .background(
                fillColor,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .accessibilityHidden(true)
    }

    private var badgeWithRing: some View {
        let ringSize = size + 6
        let ringRadius = cornerRadius + 3
        return badge
            .frame(width: ringSize, height: ringSize)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: ringRadius, style: .continuous)
                        .strokeBorder(fillColor, lineWidth: 2)
                }
            }
            .scaleEffect(isSelected && !reduceMotion ? 1.05 : 1)
            .animation(
                reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.35),
                value: isSelected
            )
    }

    // MARK: - Stable Colour & Symbol Lookup

    private static let builtInSymbols: [String: String] = Dictionary(
        uniqueKeysWithValues: Categories.builtIn.map { ($0.id, $0.symbol) }
    )

    private static let fixedColorIndices: [String: Int] = [
        // Outgoing (2 rows of 6 in quick entry; no adjacent colours match)
        "an-uong": 1,   // Note1 Terracotta (#A8452F)
        "di-lai": 5,    // Note5 Cobalt Blue (#3557A8)
        "mua-sam": 4,   // Note4 Berry (#B0446C)
        "nha-o": 2,     // Note2 Ochre (#8F6300)
        "hoa-don": 0,   // Note0 Teal (#12758F)
        "suc-khoe": 3,  // Note3 Forest Green (#2F7A4B)
        "giai-tri": 6,  // Note6 Plum (#6B4BA3)
        "hoc-tap": 0,   // Note0 Teal (#12758F)
        "gia-dinh": 1,  // Note1 Terracotta (#A8452F)
        "dau-tu": 3,    // Note3 Forest Green (#2F7A4B)
        "khac-chi": 7,  // Note7 Olive (#5A6628)
        // Incoming
        "luong": 3,     // Note3 Forest Green (#2F7A4B)
        "thuong": 2,    // Note2 Ochre (#8F6300)
        "ban-hang": 0,  // Note0 Teal (#12758F)
        "hoan-tien": 5, // Note5 Cobalt Blue (#3557A8)
        "khac-thu": 7   // Note7 Olive (#5A6628)
    ]

    static func colorIndex(for categoryID: String) -> Int {
        if let fixed = fixedColorIndices[categoryID] {
            return fixed
        }
        return categoryID.utf8.reduce(0) { ($0 + Int($1)) % LedgerColors.noteCount }
    }

    static func color(for categoryID: String?) -> Color {
        guard let categoryID else { return LedgerColors.categoryNeutral }
        return LedgerColors.note(colorIndex(for: categoryID))
    }

    static func barColor(for categoryID: String?) -> Color {
        guard let categoryID else { return LedgerColors.categoryNeutralBar }
        return LedgerColors.categoryBar(colorIndex(for: categoryID))
    }

    static func resolvedSymbol(for categoryID: String?, explicit: String? = nil) -> String {
        guard let categoryID else { return "tag.slash.fill" }
        if let builtIn = builtInSymbols[categoryID] {
            return builtIn
        }
        if let explicit, !explicit.isEmpty {
            return explicit == "tag" ? "tag.fill" : explicit
        }
        return "tag.fill"
    }
}
