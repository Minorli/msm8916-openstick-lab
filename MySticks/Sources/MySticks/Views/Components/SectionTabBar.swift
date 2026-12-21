import SwiftUI

/// Segmented sub-navigation at the top of a section page.
struct SectionTabBar<Tab: Hashable & Identifiable>: View {
    private struct Entry: Identifiable {
        let tab: Tab
        let title: String
        var id: Tab.ID { tab.id }
    }

    private let entries: [Entry]
    @Binding var selection: Tab

    init(tabs: [Tab], selection: Binding<Tab>, title: (Tab) -> String) {
        self.entries = tabs.map { Entry(tab: $0, title: title($0)) }
        self._selection = selection
    }

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(entries) { entry in Text(entry.title).tag(entry.tab) }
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
                Button(L("取消", "Cancel"), role: .cancel) {}
            } message: {
                Text(message)
            }
    }
}
