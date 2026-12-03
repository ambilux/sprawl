import AppKit

/// A board with edges. Boards without a page are infinite, which is the default.
/// The page starts at the canvas origin. One canvas unit is one pixel of the saved PNG.
struct Page: Codable, Equatable {
    static let sides: ClosedRange<CGFloat> = 16...8000

    var width: CGFloat
    var height: CGFloat
    /// Pixels per inch, which decides how large the page is on real paper (as a PDF).
    var dpi: CGFloat = 72

    var rect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    /// Nil if the size makes no sense, for example in a damaged file.
    var checked: Page? {
        Page.sides.contains(width) && Page.sides.contains(height) && (36...1200).contains(dpi) ? self : nil
    }

    static let presets: [(title: String, page: Page)] = [
        ("A4 Portrait", Page(width: 2480, height: 3508, dpi: 300)),
        ("A4 Landscape", Page(width: 3508, height: 2480, dpi: 300)),
        ("Square (1080 × 1080)", Page(width: 1080, height: 1080)),
        ("Widescreen (1920 × 1080)", Page(width: 1920, height: 1080)),
    ]

    /// What lies around the page.
    static func deskColor(dark: Bool) -> CGColor {
        dark ? CGColor(srgbRed: 0.2, green: 0.2, blue: 0.215, alpha: 1) : CGColor(srgbRed: 0.87, green: 0.875, blue: 0.89, alpha: 1)
    }

    /// Covers everything in `area` that is outside `page` (both in the coordinates of `ctx`).
    static func coverOutside(of page: CGRect, in area: CGRect, ctx: CGContext, dark: Bool) {
        ctx.saveGState()
        ctx.addRect(area)
        ctx.addRect(page)
        ctx.clip(using: .evenOdd)
        ctx.clip(to: area)
        ctx.setFillColor(deskColor(dark: dark))
        ctx.fill(area)
        ctx.restoreGState()
    }
}
