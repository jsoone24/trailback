#if !canImport(Darwin)
import Foundation

// The open-source Foundation (Windows, Linux) has no `String(localized:)`. This is the same lookup as
// Apple's, for what the core uses: the interpolated text becomes a key in the form the app's
// `Localizable.strings` uses (`%@` for values, `%lld` for whole numbers, `%lf` for decimals, `%%` for a
// literal percent sign), the translation for that key is looked up in the bundle (the Korean key itself
// when there is none), and the values are put back in with `String(format:)`. On Apple platforms this
// file is empty and Foundation's own is used. Public, so trailbackd's own words go through the same lookup.

/// Where the translations are found when the caller names no bundle: trailbackd points it at `<resources>/Localization/en.lproj`
/// for an English reader. Unset, the program's own bundle (the files beside it) is used.
public enum LocalizationSource {
    public nonisolated(unsafe) static var bundle: Bundle?
}

extension String {
    public struct LocalizationValue: ExpressibleByStringInterpolation, Sendable {
        public struct StringInterpolation: StringInterpolationProtocol, Sendable {
            public var key = ""
            public var arguments: [Argument] = []
            public init(literalCapacity: Int, interpolationCount: Int) { key.reserveCapacity(literalCapacity) }
            public mutating func appendLiteral(_ literal: String) { key += literal.replacingOccurrences(of: "%", with: "%%") }
            public mutating func appendInterpolation<T: BinaryInteger>(_ value: T) { key += "%lld"; arguments.append(.integer(Int64(value))) }
            public mutating func appendInterpolation(_ value: Double) { key += "%lf"; arguments.append(.decimal(value)) }
            public mutating func appendInterpolation(_ value: Float) { key += "%lf"; arguments.append(.decimal(Double(value))) }
            public mutating func appendInterpolation(_ value: String) { key += "%@"; arguments.append(.text(value)) }
            public mutating func appendInterpolation(_ value: Substring) { key += "%@"; arguments.append(.text(String(value))) }
            public mutating func appendInterpolation<T>(_ value: T) { key += "%@"; arguments.append(.text(String(describing: value))) }
        }
        public enum Argument: Sendable {
            case integer(Int64), decimal(Double), text(String)
            var cVarArg: any CVarArg {
                switch self {
                case .integer(let value): value
                case .decimal(let value): value
                case .text(let value): NSString(string: value)
                }
            }
        }
        public let key: String
        public let arguments: [Argument]
        public init(stringLiteral value: String) { key = value.replacingOccurrences(of: "%", with: "%%"); arguments = [] }
        public init(stringInterpolation: StringInterpolation) { key = stringInterpolation.key; arguments = stringInterpolation.arguments }
        /// A key as it is, as `String.LocalizationValue(someString)` takes it on Apple platforms.
        public init(_ key: String) { self.key = key; arguments = [] }
    }

    public init(localized value: LocalizationValue, defaultValue: LocalizationValue? = nil, table: String? = nil,
         bundle: Bundle? = nil, locale: Locale = .current, comment: StaticString? = nil) {
        let fallback = defaultValue ?? value
        let format = (bundle ?? LocalizationSource.bundle ?? .main).localizedString(forKey: value.key, value: fallback.key, table: table)
        let arguments = (format == fallback.key ? fallback : value).arguments
        self = String(format: format, locale: locale, arguments: arguments.map(\.cVarArg))
    }
}
#endif
