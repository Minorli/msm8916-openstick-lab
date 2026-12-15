import SwiftUI

/// Segmented sub-navigation at the top of a section page.
struct SectionTabBar<Tab: Hashable & Identifiable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let title: (Tab) -> String

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(tabs) { tab in Text(title(tab)).tag(tab) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A button that asks before running a destructive or disruptive action.
struct DangerButton: View {
    let title: String
    let icon: String
    let question: String
    let confirm: String
    let message: String
    var disabled = false
    let action: () -> Void
    @State private var asking = false

    var body: some View {
        Button(role: .destructive) { asking = true } label: { Label(title, systemImage: icon) }
            .controlSize(.small)
            .disabled(disabled)
            .confirmationDialog(question, isPresented: $asking) {
                Button(confirm, role: .destructive, action: action)
                Button("取消", role: .cancel) {}
            } message: {
                Text(message)
            }
    }
}
