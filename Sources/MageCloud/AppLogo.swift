import AppKit
import SwiftUI

/// The app's own mark: a cloud carrying a tunnel (local ring, link, remote dot).
/// Same geometry as `Resources/AppIcon.svg`; keep the two in step when the shape changes.
enum AppLogo {
    /// Cloud outline in a 24×24 box.
    private static let cloud = "M6 19.5A4 4 0 0 1 5.23 11.575A5.5 5.5 0 0 1 15.658 8.09A4 4 0 0 1 20.483 12.364A4 4 0 0 1 18 19.5Z"
    /// The tunnel, drawn as holes in the cloud (even-odd fill), with the ring's centre filled back in.
    private static let tunnel = "M5.3 15.2a2.3 2.3 0 1 0 4.6 0a2.3 2.3 0 1 0 -4.6 0ZM6.600 15.2a1 1 0 1 1 2 0a1 1 0 1 1 -2 0ZM9.9 14.5h4.5v1.4h-4.5ZM14.4 15.2a2 2 0 1 0 4 0a2 2 0 1 0 -4 0Z"

    /// Full-colour tile, a small version of the Dock icon.
    static let tile: NSImage? = image("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
    <defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FF8048"/><stop offset="1" stop-color="#E63E1C"/></linearGradient></defs>
    <rect width="24" height="24" rx="5.5" fill="url(#g)"/>
    <path transform="translate(2.4 2.5) scale(0.8)" fill="#fff" fill-rule="evenodd" d="\(cloud)\(tunnel)"/>
    </svg>
    """)

    /// Menu bar glyphs (template images, so macOS tints them for light and dark menu bars).
    static let menuBar: NSImage? = template("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="1 3.500 22 17">
    <path fill="none" stroke="#000" stroke-width="1.5" stroke-linejoin="round" d="\(cloud)"/>
    <path fill="none" stroke="#000" stroke-width="1.3" d="M8.800 15.2h5.2M5.900 15.2a1.450 1.450 0 1 0 2.900 0a1.450 1.450 0 1 0 -2.900 0Z"/>
    <circle cx="15.700" cy="15.200" r="1.900" fill="#000"/>
    </svg>
    """)

    /// Filled variant, shown while a production connection is open.
    static let menuBarFilled: NSImage? = template("""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="1 3.500 22 17">
    <path fill="#000" fill-rule="evenodd" d="\(cloud)\(tunnel)"/>
    </svg>
    """)

    private static func image(_ svg: String) -> NSImage? { NSImage(data: Data(svg.utf8)) }

    private static func template(_ svg: String) -> NSImage? {
        guard let image = image(svg) else { return nil }
        image.size = NSSize(width: 22, height: 17)
        image.isTemplate = true
        return image
    }
}
