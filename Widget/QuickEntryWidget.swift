import SwiftUI
import WidgetKit

@main
struct QuickEntryWidgetBundle: WidgetBundle {
    var body: some Widget {
        QuickEntryWidget()
    }
}

private struct WidgetEntry: TimelineEntry {
    let date = Date()
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> WidgetEntry { WidgetEntry() }

    func getSnapshot(in context: Context, completion: @escaping (WidgetEntry) -> Void) {
        completion(WidgetEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WidgetEntry>) -> Void) {
        completion(Timeline(entries: [WidgetEntry()], policy: .never))
    }
}

private struct QuickEntryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickEntryWidget", provider: Provider()) { _ in
            QuickEntryWidgetView()
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName("Nhập nhanh")
        .description("Chọn danh mục để nhập giao dịch.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
