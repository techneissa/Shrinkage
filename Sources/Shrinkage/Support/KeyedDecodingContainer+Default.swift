import Foundation

extension KeyedDecodingContainer {
    /// The stored value, or `fallback` when the key is missing or its value
    /// no longer decodes. Settings saved by an older build keep every field
    /// they have and take defaults for the rest.
    func value<T: Decodable>(_ key: Key, default fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}
