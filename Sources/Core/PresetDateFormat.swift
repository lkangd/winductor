import Foundation

/// Preset names become user data when saved. Both date uses follow the current region.
public enum PresetDateFormat: String {
    case defaultName = "MM-dd HH:mm"
    case savedAt = "yyyy-MM-dd HH:mm"

    public func formatter(timeZone: TimeZone = .current, locale: Locale = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }
}
