import Foundation

/// Bewertungsseite im App Store (Spezifikation Phase 18.1).
nonisolated enum ReviewLink {
    /// Die Apple ID der App aus App Store Connect. Ohne sie gibt es keine Bewertungszeile.
    static let appID = "6854181989"

    /// Seite zum Schreiben einer Bewertung. Ohne App ID gibt es keine URL.
    static func url(appID: String = ReviewLink.appID) -> URL? {
        guard !appID.isEmpty, appID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(appID)?action=write-review")
    }
}
