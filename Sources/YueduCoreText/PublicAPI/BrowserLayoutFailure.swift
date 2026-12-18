import Foundation

/// Why a chapter was not laid out. Layout refuses only a chapter with no body: what
/// admission reports (`BrowserLayoutCapabilityReport.unsupportedFeatures`) is laid out
/// with less than its CSS asks, every character kept.
public enum BrowserLayoutFailure: Error {
    case emptyBody
    /// No longer thrown: a chapter is laid out whatever admission reports.
    case unsupportedFrontendCapabilities
    /// No longer thrown: a ruby the layout cannot set is laid out inline.
    case unsupportedRubySubset
    /// No longer thrown: a text-indent outside the subset indents nothing.
    case unsupportedTextIndentSubset
}
