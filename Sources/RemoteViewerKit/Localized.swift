import Foundation

/// Sichtbarer Text dieses Pakets in der Sprache des Mac. Im Code steht Englisch; die deutsche Fassung liegt in
/// `Resources/Localizable.xcstrings`. Protokolle und Kommandozeilen-Ausgaben bleiben englisch und gehen nicht hier durch.
func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}
