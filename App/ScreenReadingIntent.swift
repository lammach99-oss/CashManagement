import AppIntents
import CashCore
import Foundation
import Photos
import PhotosUI
import SwiftUI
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
        let url = image.fileURL
        let scoped = url?.startAccessingSecurityScopedResource() == true
        defer { if scoped { url?.stopAccessingSecurityScopedResource() } }
        let created = try? url?.resourceValues(forKeys: [.creationDateKey]).creationDate
        let taken = min(created ?? Date(), Date())
        let capture = await ScreenCapture.recognize(image.data, capturedAt: taken)
        try QuickEntryRouter.shared.queue(capture)
        return .result()
    }
}

enum ScreenCaptureError: LocalizedError, Sendable {
    case pending, noAccess, noRecent, unavailable, receipt, notices, unreadable

    var errorDescription: String? {
        switch self {
        case .pending: return "Hãy kiểm tra ảnh trước rồi thử lại."
        case .noAccess: return "Không có quyền đọc ảnh mới nhất. Hãy chọn ảnh dư nợ."
        case .noRecent: return "Không tìm thấy ảnh chụp trong 15 phút qua. Hãy chọn ảnh dư nợ."
        case .unavailable: return "Không mở được ảnh. Hãy chọn ảnh khác."
        case .receipt: return "Đây là biên lai. Thẻ chưa thay đổi. Hãy chọn ảnh dư nợ."
        case .notices: return "Đây là danh sách thông báo. Thẻ chưa thay đổi. Hãy chọn ảnh dư nợ."
        case .unreadable: return "Không đọc được dư nợ. Thẻ chưa thay đổi. Hãy chọn ảnh khác."
        }
    }
}

struct ScreenCapture: Sendable {
    let reading: ScreenReading?
    var cardIssue: ScreenCaptureError?

    @MainActor static func requireAvailable() throws {
        if try BackupStore.shared.captureBlocked {
            throw BackupStore.shared.writeError ?? NoticeError.restorePending
        }
    }

    static func isRecent(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age <= 15 * 60
    }

    static func latestScreenshot() async throws -> Self {
        var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if access == .notDetermined {
            access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard access == .authorized || access == .limited else { throw ScreenCaptureError.noAccess }
        try Task.checkCancellation()
        let albums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots,
                                                              options: nil)
        guard let album = albums.firstObject else { throw ScreenCaptureError.noRecent }
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        guard let asset = PHAsset.fetchAssets(in: album, options: options).firstObject,
              let date = asset.creationDate, isRecent(date, now: Date()) else {
            throw ScreenCaptureError.noRecent
        }
        let request = PHImageRequestOptions()
        request.isNetworkAccessAllowed = false
        let data: Data? = await withCheckedContinuation { continuation in
            _ = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        guard let data else { throw ScreenCaptureError.unavailable }
        try Task.checkCancellation()
        return await recognize(data, capturedAt: date)
    }

    @MainActor
    static func recognize(_ item: PhotosPickerItem) async throws -> Self {
        try requireAvailable()
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        var created: Date?
        if let id = item.itemIdentifier, access == .authorized || access == .limited {
            created = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject?.creationDate
        }
        let taken = min(created ?? Date(), Date())
        let data = try? await item.loadTransferable(type: Data.self)
        try Task.checkCancellation()
        guard let data else { throw ScreenCaptureError.unavailable }
        let capture = await recognize(data, capturedAt: taken)
        try Task.checkCancellation()
        try requireAvailable()
        return capture
    }

    static func recognize(_ data: Data, capturedAt: Date = Date()) async -> Self {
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
                #if DEBUG
                if BackupEnvironment.demo {
                    for line in lines {
                        let box = [line.box.minX, line.box.minY, line.box.maxX, line.box.maxY].map { Int($0 * 1000) }
                        FileHandle.standardError.write(Data("screen \(box) \(line.text)\n".utf8))
                    }
                }
                #endif
                let titles = lines.filter { $0.box.midY < 0.3 }.map {
                    $0.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                var result = Self(reading: ScreenReading.read(lines, capturedAt: capturedAt,
                                                              calendar: LedgerFormat.calendar))
                if case .notices? = result.reading {
                    result.cardIssue = .notices
                } else if titles.contains(where: { $0.hasPrefix("giao dich thanh cong") }) {
                    result.cardIssue = .receipt
                }
                return result
            } catch {
                return Self(reading: nil)
            }
        }.value
    }
}
