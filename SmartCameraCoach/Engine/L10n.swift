import Foundation

/// Tiny two-language helper. The language is stored under the "language" key
/// ("en" or "ar") by the settings screen.
func tr(_ en: String, _ ar: String) -> String {
    UserDefaults.standard.string(forKey: "language") == "ar" ? ar : en
}
