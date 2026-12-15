import SwiftUI

extension View {
    /// The standard card: 18 pt inset on the native card background.
    func cardStyle() -> some View {
        padding(18).background(NativeCardBackground())
    }
}

/// A full-width card with a titled icon header.
struct PanelCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, _ icon: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }
}
