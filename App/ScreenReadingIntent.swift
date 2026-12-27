import AppIntents
import CashCore
import Foundation
import ImageIO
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
        let capture = await ScreenCapture.recognize(image.data, shortcutTime: Date())
        try QuickEntryRouter.shared.queue(capture)
        return .result()
    }
}

enum ScreenCaptureError: LocalizedError, Sendable {
    case pending, choose, noAccess, noRecent, unavailable, receipt, notices, debt, balance, unreadable

    var errorDescription: String? { message(wallet: false) }

    func message(wallet: Bool) -> String {
        let kind = wallet ? "số dư" : "dư nợ"
        switch self {
        case .choose: return "Hãy chọn ảnh \(kind)."
        case .pending: return "Hãy kiểm tra ảnh trước rồi thử lại."
        case .noAccess: return "Không có quyền đọc ảnh mới nhất. Hãy chọn ảnh \(kind)."
        case .noRecent: return "Không tìm thấy ảnh chụp trong 15 phút qua. Hãy chọn ảnh \(kind)."
        case .unavailable: return "Không mở được ảnh. Hãy chọn ảnh khác."
        case .receipt: return "Đây là biên lai nên thẻ chưa thay đổi."
        case .notices: return "Đây là danh sách thông báo nên thẻ chưa thay đổi."
        case .debt: return "Đây là ảnh dư nợ nên thẻ chưa thay đổi."
        case .balance: return "Đây là ảnh số dư nên thẻ chưa thay đổi."
        case .unreadable: return "Không đọc được \(kind). Thẻ chưa thay đổi. Hãy chọn ảnh khác."
        }
    }
}

struct ScreenCapture: Sendable {
    let reading: ScreenReading?
    var cardIssue: ScreenCaptureError?
    var capturedAt: Date?
    var amounts: [ScreenReading.Amount] = []
    var recognizedLines: [String] = []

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
        if access == .limited { throw ScreenCaptureError.choose }
        guard access == .authorized else { throw ScreenCaptureError.noAccess }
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
        let result = await recognize(data, capturedAt: date)
        guard isRecent(result.capturedAt ?? date, now: Date()) else { throw ScreenCaptureError.noRecent }
        return result
    }

    @MainActor
    static func recognize(_ item: PhotosPickerItem) async throws -> Self {
        try requireAvailable()
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        var created: Date?
        if let id = item.itemIdentifier, access == .authorized || access == .limited {
            created = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject?.creationDate
        }
        let data = try? await item.loadTransferable(type: Data.self)
        try Task.checkCancellation()
        guard let data else { throw ScreenCaptureError.unavailable }
        let capture = await recognize(data, capturedAt: created)
        try Task.checkCancellation()
        try requireAvailable()
        return capture
    }

    private static func imageDate(_ data: Data, absolute: Bool) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let png = properties[kCGImagePropertyPNGDictionary as String] as? [String: Any]
        if absolute, exif?[kCGImagePropertyExifOffsetTimeOriginal as String] == nil { return nil }
        return imageDate(original: exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String,
                         offset: exif?[kCGImagePropertyExifOffsetTimeOriginal as String] as? String,
                         png: png?[kCGImagePropertyPNGCreationTime as String] as? String)
    }

    static func imageDate(original: String?, offset: String?, png: String?) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone.current
        if let original {
            format.dateFormat = offset == nil ? "yyyy:MM:dd HH:mm:ss" : "yyyy:MM:dd HH:mm:ssXXXXX"
            if let date = format.date(from: original + (offset ?? "")) { return date }
        }
        guard let png else { return nil }
        for pattern in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
                        "EEE, dd MMM yyyy HH:mm:ss z", "yyyy-MM-dd HH:mm:ssXXXXX",
                        "yyyy-MM-dd HH:mm:ss", "yyyy:MM:dd HH:mm:ss"] {
            format.dateFormat = pattern
            if let date = format.date(from: png) { return date }
        }
        return nil
    }

    static func recognize(_ data: Data, capturedAt: Date? = nil, shortcutTime: Date? = nil) async -> Self {
        await Task.detached(priority: .userInitiated) {
            // A clock without a time zone is only right where the picture was taken. The photo library knows better.
            let taken = imageDate(data, absolute: true) ?? capturedAt ?? imageDate(data, absolute: false)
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
                let titles = lines.filter { $0.box.midY < 0.3 }.map {
                    $0.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let reading = ScreenReading.read(lines, capturedAt: taken ?? shortcutTime, calendar: LedgerFormat.calendar)
                var result = Self(reading: reading, capturedAt: taken)
                if case .notices? = result.reading {
                    result.cardIssue = .notices
                } else if titles.contains(where: { $0.hasPrefix("giao dich thanh cong") }) {
                    result.cardIssue = .receipt
                }
                if reading == nil {
                    if result.cardIssue == nil, lines.contains(where: { $0.isReceiptTitle }) { result.cardIssue = .receipt }
                    result.recognizedLines = lines.sorted { $0.box.midY < $1.box.midY }.map(\.text)
                    // A partial debt page must not offer a credit limit as a wallet balance.
                    if result.cardIssue == nil, lines.contains(where: { line in
                        let key = line.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        return key.contains("tong phai tra") || key.contains("hoa don can thanh toan") ||
                            key.contains("han muc kha dung")
                    }) {
                        result.cardIssue = .debt
                    }
                    if result.cardIssue == nil { result.amounts = ScreenReading.amounts(lines) }
                }
                return result
            } catch {
                return Self(reading: nil)
            }
        }.value
    }
}
