import SwiftUI
import AppKit
import TabfoldCore

enum Glyph: String {
    case brand, complete, paused, stack, clock, settings, shield, arrow, folder, undo, pause, play, close, quit, refresh, external
    var paths: String {
        switch self {
        case .complete: #"<path fill="black" stroke="none" fill-rule="evenodd" d="M1.4 6.5a3 3 0 0 1 3-3h5.5l2.5 2.4h7.2a3 3 0 0 1 3 3v8.7a3 3 0 0 1-3 3H4.4a3 3 0 0 1-3-3zM6 13.2l4.3 4.3 7.8-7.8-1.8-1.8-6 6-2.5-2.5z"/>"#
        case .brand: #"<path d="M2.5 6.5a2 2 0 0 1 2-2h5L12 7h7.5a2 2 0 0 1 2 2v8.5a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z"/><path d="M3 11.5h18M7 15.5h4"/>"#
        case .paused: #"<path d="M10 19.5H4.5a2 2 0 0 1-2-2v-11a2 2 0 0 1 2-2h5L12 7h7.5a2 2 0 0 1 2 2v1M3 11.5h8M15.5 14v6M20.5 14v6"/>"#
        case .stack: #"<rect x="3" y="8" width="18" height="13" rx="2.7"/><path d="M5.5 4.5h13M9 1.5h6"/>"#
        case .clock: #"<path d="M3 11a9 9 0 1 1 2.3 7.1M3 5.5V11h5M12 7v5l3.5 2"/>"#
        case .settings: #"<path d="M3 7h4m5 0h9M3 17h9m5 0h4"/><circle cx="9.5" cy="7" r="2.6"/><circle cx="14.5" cy="17" r="2.6"/>"#
        case .shield: #"<path d="M12 2.5 4 6v5c0 4.7 3.1 8.3 8 10.5 4.9-2.2 8-5.8 8-10.5V6zM8.5 11.5l2.5 2.6 4.5-4.6"/>"#
        case .arrow: #"<path d="m9 5 7 7-7 7"/>"#
        case .folder: #"<path d="M2.5 6.5a2 2 0 0 1 2-2H10l2 2.5h7.5a2 2 0 0 1 2 2v8.5a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2zM3 10h18"/>"#
        case .undo: #"<path d="m8 4-6 6 6 6M3 10h11a7 7 0 0 1 7 7v2"/>"#
        case .pause: #"<path d="M8 5v14m8-14v14" stroke-width="3.4"/>"#
        case .play: #"<path d="m6 4 13 8-13 8z"/>"#
        case .close: #"<path d="M6 6l12 12M18 6 6 18"/>"#
        case .quit: #"<path d="M12 2.8V12m-5.5-6a8.5 8.5 0 1 0 11 0"/>"#
        case .refresh: #"<path d="M19.8 8A8.5 8.5 0 1 0 20 16M20 3v5h-5"/>"#
        case .external: #"<path d="M9 5H5a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-4M13 3h8v8M21 3 10 14"/>"#
        }
    }

    @MainActor func image(edge: CGFloat = 24) -> NSImage {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 24 24" fill="none" stroke="#000000" stroke-width="\(self == .brand || self == .paused ? "2.15" : "1.8")" stroke-linecap="round" stroke-linejoin="round">\(paths)</svg>
        """
        let result = NSImage(data: Data(svg.utf8)) ?? NSImage(size: .init(width: edge, height: edge))
        result.size = NSSize(width: edge, height: edge)
        result.isTemplate = true
        return result
    }
}

/// Use the same native symbol as the Ardia sidebar when one is available.
struct GroupMark: View {
    let icon: SidebarIcon
    var body: some View {
        if let name = icon.symbol, let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
                .frame(width: 16, height: 16).accessibilityHidden(true)
        } else {
            Icon(.folder)
        }
    }
}

struct Icon: View {
    let glyph: Glyph
    let size: CGFloat
    init(_ glyph: Glyph, _ size: CGFloat = 16) { self.glyph = glyph; self.size = size }
    var body: some View {
        Image(nsImage: glyph.image()).renderingMode(.template).resizable()
            .aspectRatio(contentMode: .fit).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
