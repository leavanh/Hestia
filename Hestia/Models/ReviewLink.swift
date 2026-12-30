import Foundation

/// Bewertungsseite im App Store (Spezifikation Phase 18.1).
nonisolated enum ReviewLink {
    /// Die Apple ID der App aus App Store Connect. Leer, solange die App dort nicht angelegt ist (Phase 19), dann
    /// gibt es keine Bewertungszeile.
    static let appID = ""

    /// Seite zum Schreiben einer Bewertung. Ohne App ID gibt es keine URL.
    static func url(appID: String = ReviewLink.appID) -> URL? {
        guard !appID.isEmpty, appID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(appID)?action=write-review")
    }
}
