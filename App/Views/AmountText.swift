import SwiftUI

struct AmountText: View {
    let value: String
    var smallerCurrency: Bool = false

    var body: some View {
        let minimumScale: CGFloat = 0.7
        let text = ViewThatFits(in: .horizontal) {
            ScalableLine(minimumScale: minimumScale) {
                renderedText
                    .lineLimit(1)
                    .minimumScaleFactor(minimumScale)
            }
            renderedText
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()

        if value.contains(LedgerFormat.maskedAmount) {
            text.accessibilityLabel(LedgerFormat.spoken(value))
        } else {
            text
        }
    }

    private var renderedText: Text {
        guard smallerCurrency, value.hasSuffix("₫") else {
            return Text(verbatim: value)
        }
        let numberPart = value.dropLast().trimmingCharacters(in: .whitespaces)
        return Text(verbatim: numberPart)
            + Text(verbatim: "\u{2009}₫").font(.title3.weight(.semibold))
    }
}

// ViewThatFits checks ideal width. Report the smallest readable line for that
// check, but use the full font size whenever the actual proposal allows it.
private struct ScalableLine: Layout {
    let minimumScale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(.unspecified)
        let minimum = (size.width * minimumScale).rounded(.up) + 1
        let width = min(size.width, max(minimum, proposal.width ?? minimum))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}
