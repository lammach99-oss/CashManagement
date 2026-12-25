import Foundation

public enum SignatureReminder {
    public static func expiration(in profile: Data) -> Date? {
        // The CMS envelope is binary. Decode only the embedded XML property list.
        guard let start = profile.range(of: Data("<plist".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.upperBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: profile[start.lowerBound..<end.upperBound], options: [], format: nil
              ) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    public static func schedule(expiration: Date, now: Date) -> [(hoursBefore: Int, fireDate: Date)] {
        [24, 3].compactMap { hours in
            let date = expiration.addingTimeInterval(-Double(hours * 3600))
            return date > now ? (hours, date) : nil
        }
    }
}
