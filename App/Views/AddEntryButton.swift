import SwiftUI

/// The round button in the middle of the bottom bar: Liquid Glass without glow or shadow.
struct AddEntryButton: View {
    static let size: CGFloat = 56

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Fixed size: the bar keeps its height at every text size.
            Image(systemName: "plus")
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: Self.size, height: Self.size)
                .modifier(AddEntrySurface(plain: reduceTransparency))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Thêm giao dịch")
        .accessibilityShowsLargeContentViewer {
            Label("Thêm giao dịch", systemImage: "plus")
        }
    }
}

private struct AddEntrySurface: ViewModifier {
    let plain: Bool
    private var tint: Color { Color("AddButton") }

    func body(content: Content) -> some View {
        if plain {
            content.background(tint, in: Circle())
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(tint).interactive(), in: Circle())
        } else {
            content
                .background(tint, in: Circle())
                .overlay {
                    Circle().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                }
        }
    }
}
