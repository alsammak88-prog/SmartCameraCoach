import Foundation

/// The app is English only now. The second argument is kept so old call sites
/// compile; it is never shown.
func tr(_ en: String, _ ar: String = "") -> String {
    en
}
