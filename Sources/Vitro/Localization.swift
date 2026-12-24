import Foundation

/// Looks up a UI string in the app bundle's `Localizable.strings`.
/// Returns `key` unchanged when running as a headless CLI/test binary or in English.
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// Formats a localized string using printf-style placeholders (`%@`, `%lld`, etc.).
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: .current, arguments: args)
}

/// Evaluates a switch/expression closure and localizes the resulting key.
func L(_ body: () -> String) -> String {
    L(body())
}
