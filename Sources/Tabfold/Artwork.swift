import SwiftUI
import AppKit
import TabfoldCore

/// The sheepdog in the menu bar, with one expression per state. Everything else in the app uses the system's own symbols.
enum Glyph: String, CaseIterable {
    /// Watching, sorting because someone asked, just grouped, asleep, and something to look at.
    case brand, working, complete, paused, attention

    var meaning: String {
        switch self {
        case .brand: "Watching"
        case .working: "Sorting"
        case .complete: "Just grouped"
        case .paused: "Paused"
        case .attention: "Needs you"
        }
    }

    /// Shapes on a 24 point grid. They fill by the even-odd rule, so an eye inside the head is a hole.
    private var path: String {
        switch self {
        case .brand: Self.head + Self.ear + Self.nose + Self.eye
        case .working: Self.head + Self.ear + Self.nose + Self.eye + Self.dots
        case .complete: Self.smilingHead + Self.raisedEar + Self.loweredNose
        case .paused: Self.sleepingHead + Self.ear + Self.nose
        case .attention: Self.alertHead + Self.raisedEar + Self.loweredNose + Self.exclamationMark
        }
    }

    // The ear is down while the dog watches, works or sleeps.
    private static let ear = "M7.74 5.21L8.44 9.72C8.59 10.71 7.79 11.6 6.78 11.56L1.98 11.34C1.6 11.33 1.41 10.87 1.67 10.59L6.97 4.97C7.23 4.7 7.68 4.84 7.74 5.21Z"
    private static let nose = "M22.9 11.56L22.9 11.84C22.9 12.76 22.16 13.5 21.24 13.5L20.26 13.5C19.34 13.5 18.6 12.76 18.6 11.84L18.6 11.56C18.6 10.64 19.34 9.9 20.26 9.9L21.24 9.9C22.16 9.9 22.9 10.64 22.9 11.56Z"
    private static let eye = "M10.35 8.7C10.35 9.39 10.91 9.95 11.6 9.95C12.29 9.95 12.85 9.39 12.85 8.7C12.85 8.01 12.29 7.45 11.6 7.45C10.91 7.45 10.35 8.01 10.35 8.7Z"
    private static let head = "M14.21 6.71L14.57 8.79C14.76 9.89 15.72 10.7 16.84 10.7L17.904 10.7C17.803 10.967 17.75 11.257 17.75 11.56L17.75 11.84C17.75 13.229 18.871 14.35 20.26 14.35L20.8 14.35L20.8 16.7C20.8 18.69 19.19 20.3 17.2 20.3L4.6 20.3C2.61 20.3 1 18.69 1 16.7L1 11.947C1.24 12.178 1.566 12.329 1.954 12.34L1.934 12.339L6.734 12.559C8.375 12.624 9.673 11.184 9.429 9.57L8.728 5.057C8.679 4.753 8.548 4.497 8.365 4.3L11.36 4.3C12.77 4.3 13.97 5.32 14.21 6.71Z"
    private static let sleepingHead = "M1.954 12.34L1.934 12.339L2.8 12.379L2.8 16.7C2.8 17.696 3.604 18.5 4.6 18.5L17.2 18.5C18.196 18.5 19 17.696 19 16.7L19 14.01C19.369 14.227 19.8 14.35 20.26 14.35L20.8 14.35L20.8 16.7C20.8 18.69 19.19 20.3 17.2 20.3L4.6 20.3C2.61 20.3 1 18.69 1 16.7L1 11.947C1.24 12.178 1.566 12.329 1.954 12.34ZM15.003 13.028C15.347 13.306 15.4 13.809 15.122 14.153C13.535 16.116 11.665 16.116 10.078 14.153C9.8 13.809 9.853 13.306 10.197 13.028C10.541 12.75 11.044 12.803 11.322 13.147C12.269 14.318 12.931 14.318 13.878 13.147C14.156 12.803 14.659 12.75 15.003 13.028ZM14.21 6.71L14.57 8.79C14.76 9.89 15.72 10.7 16.84 10.7L17.904 10.7C17.803 10.967 17.75 11.257 17.75 11.56L17.75 11.84C17.75 12.069 17.78 12.291 17.84 12.5L16.84 12.5C14.845 12.5 13.136 11.06 12.796 9.097L12.436 7.016C12.345 6.485 11.89 6.1 11.36 6.1L8.89 6.1L8.728 5.057C8.679 4.753 8.548 4.497 8.365 4.3L11.36 4.3C12.77 4.3 13.97 5.32 14.21 6.71Z"
    private static let dots = "M15.4 6.2A1.15 1.15 0 1 1 17.7 6.2A1.15 1.15 0 1 1 15.4 6.2ZM18.4 6.2A1.15 1.15 0 1 1 20.7 6.2A1.15 1.15 0 1 1 18.4 6.2ZM21.4 6.2A1.15 1.15 0 1 1 23.7 6.2A1.15 1.15 0 1 1 21.4 6.2Z"

    // It goes up when there is something to tell, and the head makes room for it.
    private static let raisedEar = "M4.18 2.28L7.25 4.81C7.7 5.19 7.68 5.88 7.22 6.23L1.89 10.24C1.38 10.62 0.66 10.17 0.79 9.54L2.08 3.03C2.27 2.07 3.42 1.66 4.18 2.28Z"
    private static let loweredNose = "M22.9 13.56L22.9 13.84C22.9 14.76 22.16 15.5 21.24 15.5L20.26 15.5C19.34 15.5 18.6 14.76 18.6 13.84L18.6 13.56C18.6 12.64 19.34 11.9 20.26 11.9L21.24 11.9C22.16 11.9 22.9 12.64 22.9 13.56Z"
    private static let smilingHead = "M14.21 8.71L14.57 10.79C14.76 11.89 15.72 12.7 16.84 12.7L17.904 12.7C17.803 12.967 17.75 13.257 17.75 13.56L17.75 13.84C17.75 15.229 18.871 16.35 20.26 16.35L20.8 16.35L20.8 17.107C18.766 17.974 17.149 17.769 15.589 16.443C15.336 16.228 14.957 16.259 14.743 16.511C14.528 16.764 14.559 17.143 14.811 17.357C16.596 18.874 18.519 19.2 20.728 18.42C20.395 20.064 18.943 21.3 17.2 21.3L4.6 21.3C2.61 21.3 1 19.69 1 17.7L1 12.25C1 12.16 1.04 12.07 1.12 12.01L8.62 6.36C8.67 6.32 8.74 6.3 8.8 6.3L11.36 6.3C12.77 6.3 13.97 7.32 14.21 8.71ZM9.068 11.046C8.845 11.395 8.947 11.858 9.296 12.082C9.645 12.305 10.108 12.203 10.332 11.854C11.103 10.649 11.497 10.649 12.268 11.854C12.492 12.203 12.955 12.305 13.304 12.082C13.653 11.858 13.755 11.395 13.532 11.046C12.17 8.918 10.43 8.918 9.068 11.046Z"
    private static let alertHead = "M14.21 8.71L14.57 10.79C14.76 11.89 15.72 12.7 16.84 12.7L17.904 12.7C17.803 12.967 17.75 13.257 17.75 13.56L17.75 13.84C17.75 15.229 18.871 16.35 20.26 16.35L20.8 16.35L20.8 17.7C20.8 19.69 19.19 21.3 17.2 21.3L4.6 21.3C2.61 21.3 1 19.69 1 17.7L1 12.25C1 12.16 1.04 12.07 1.12 12.01L8.62 6.36C8.67 6.32 8.74 6.3 8.8 6.3L11.36 6.3C12.77 6.3 13.97 7.32 14.21 8.71ZM10.05 10.8C10.05 11.49 10.61 12.05 11.3 12.05C11.99 12.05 12.55 11.49 12.55 10.8C12.55 10.11 11.99 9.55 11.3 9.55C10.61 9.55 10.05 10.11 10.05 10.8Z"
    private static let exclamationMark = "M18.15 2.55A1.25 1.25 0 0 1 20.65 2.55L20.65 5.65A1.25 1.25 0 0 1 18.15 5.65ZM18.1 9.1A1.3 1.3 0 1 1 20.7 9.1A1.3 1.3 0 1 1 18.1 9.1Z"

    @MainActor func image(edge: CGFloat = 24) -> NSImage {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 24 24"><path fill="#000000" fill-rule="evenodd" d="\(path)"/></svg>
        """
        let result = NSImage(data: Data(svg.utf8)) ?? NSImage(size: .init(width: edge, height: edge))
        result.size = NSSize(width: edge, height: edge)
        result.isTemplate = true
        return result
    }
}

/// The dog inside a window, where it stands beside its name or its meaning.
struct BrandMark: View {
    let glyph: Glyph
    var edge: CGFloat = 20
    var body: some View {
        Image(nsImage: glyph.image()).renderingMode(.template).resizable().scaledToFit()
            .frame(width: edge, height: edge).accessibilityHidden(true)
    }
}

/// What each expression in the menu bar means.
struct MarkLegend: View {
    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(Glyph.allCases, id: \.self) { glyph in
                VStack(spacing: 5) {
                    BrandMark(glyph: glyph, edge: 26)
                    Text(glyph.meaning).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
            }
        }.padding(.vertical, 4)
    }
}

/// The same symbol as in the Ardia sidebar when there is one.
struct GroupMark: View {
    let icon: SidebarIcon
    var body: some View {
        let name = icon.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? "folder"
        Image(systemName: name).imageScale(.medium).frame(width: 20).accessibilityHidden(true)
    }
}
