import SwiftUI

/// How articles look, chosen in the article menu and kept across launches (`@AppStorage`).

/// The colours of the page and of the app around it.
enum Theme: String, CaseIterable, Identifiable {
    case system, light, sepia, dark

    var id: String { rawValue }

    var name: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .sepia: return "Sepia"
        case .dark: return "Dark"
        }
    }

    /// The app's own appearance around the article: nil follows the system's.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light, .sepia: return .light
        case .dark: return .dark
        }
    }

    /// What shows beyond the page's ends when it is pulled past them; nil leaves WebKit's own.
    var pageEdge: UIColor? {
        switch self {
        case .system, .light: return nil
        case .sepia: return UIColor(red: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case .dark: return .black
        }
    }
}

/// The face of the article's text. Wikipedia's own is a sans serif, with serif headings.
enum Typeface: String, CaseIterable, Identifiable {
    case standard, serif

    var id: String { rawValue }

    var name: String {
        switch self {
        case .standard: return "Sans Serif"
        case .serif: return "Serif"
        }
    }
}

/// The part of the injected stylesheet that follows the reader's choices. It sits in a style
/// element of its own (`ArticleServer.lookID`), so that a change can be applied to the page on
/// screen without loading it again.
enum Look {
    /// Every element's colours forced, so that text stays readable whatever colours the article's
    /// own styles give it. That also takes away colours that carry meaning (a legend's swatches);
    /// Wikipedia's own night mode keeps them, but leaves light text on some light cells.
    private static let dark = """
        html,body{background:#000!important}
        body,body *{color:#e6e6e6!important;background-color:transparent!important;background-image:none!important;border-color:#555!important}
        a,a:visited{color:#7ab8ff!important}
        """

    private static let sepia = """
        html,body{background:#f4ecd8!important}
        body,body *{color:#3b2f1e!important;background-color:transparent!important;background-image:none!important;border-color:#cbb994!important}
        a,a:visited{color:#8a4a0f!important}
        """

    /// The system's serif (New York) for the text; code keeps its monospace, which it sets itself.
    private static let serif = """
        body{font-family:ui-serif,"New York",Georgia,serif!important}
        """

    static func css(_ theme: Theme, _ typeface: Typeface) -> String {
        var css: String
        switch theme {
        case .system: css = "@media (prefers-color-scheme: dark){\n\(dark)\n}"
        case .light: css = ""
        case .sepia: css = sepia
        case .dark: css = dark
        }
        if typeface == .serif { css += "\n" + serif }
        return css
    }
}
