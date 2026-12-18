import SwiftUI

extension View {
    /// On the Mac a Form defaults to a two-column layout that pushes labels into a narrow
    /// left column and crowds sheets. Use the grouped layout iPhone and iPad already show.
    @ViewBuilder
    func groupedFormOnMac() -> some View {
#if os(macOS)
        formStyle(.grouped)
#else
        self
#endif
    }

    /// Mac sheets size to their content, which leaves a grouped form cramped. iOS ignores this.
    @ViewBuilder
    func macSheetSize(minWidth: CGFloat, minHeight: CGFloat) -> some View {
#if os(macOS)
        frame(minWidth: minWidth, minHeight: minHeight)
#else
        self
#endif
    }
}
