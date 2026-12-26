import AppIntents
import CashCore
import Foundation
import UniformTypeIdentifiers
import Vision

struct ScreenReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Đọc ảnh màn hình"
    static let openAppWhenRun = true

    @Parameter(title: "Ảnh màn hình", supportedContentTypes: [.image])
    var image: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        try ScreenCapture.requireAvailable()
        let capture = await ScreenCapture.recognize(image.data)
        try QuickEntryRouter.shared.queue(capture)
        return .result()
    }
}

enum ScreenCaptureError: LocalizedError {
    case pending

    var errorDescription: String? { "Hãy kiểm tra ảnh trước rồi thử lại." }
}

struct ScreenCapture: Sendable {
    let reading: ScreenReading?

    @MainActor static func requireAvailable() throws {
        if try BackupStore.shared.captureBlocked {
            throw BackupStore.shared.writeError ?? NoticeError.restorePending
        }
    }

    static func recognize(_ data: Data) async -> Self {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let languages = (try? request.supportedRecognitionLanguages()) ?? []
            let vietnamese = languages.contains("vi-VT") ? "vi-VT" : languages.first { $0.hasPrefix("vi") }
            request.recognitionLanguages = [vietnamese, "en-US"].compactMap { $0 }
            do {
                try VNImageRequestHandler(data: data, options: [:]).perform([request])
                let lines = (request.results ?? []).compactMap { observation -> ScreenReading.Line? in
                    guard let text = observation.topCandidates(1).first?.string else { return nil }
                    let box = observation.boundingBox
                    return ScreenReading.Line(text: text, box: CGRect(x: box.minX, y: 1 - box.maxY,
                                                                       width: box.width, height: box.height))
                }
                return Self(reading: ScreenReading.read(lines, calendar: LedgerFormat.calendar))
            } catch {
                return Self(reading: nil)
            }
        }.value
    }
}
