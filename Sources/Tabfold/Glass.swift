import SwiftUI

// All surfaces use standard system styles. macOS supplies the material,
// appearance, interaction and accessibility behavior.
extension View {
    func primaryAction() -> some View { buttonStyle(.glassProminent) }
    func secondaryAction() -> some View { buttonStyle(.glass) }
    func groupedControls() -> some View { GlassEffectContainer { self } }
}
