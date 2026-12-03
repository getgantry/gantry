import SwiftUI
import AppCore

/// The section bar of the container detail. Nine tabs do not fit the minimum
/// window, so the last tabs move to a More menu when the pane is too narrow.
struct ContainerDetailTabBar: View {
    typealias Tab = ContainerDetailView.DetailTab

    let tabs: [Tab]
    @Binding var selection: Tab

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(keeps, id: \.self) { keep in
                compact(TabOverflow(tabs, keep: keep))
            }
        }
    }

    /// All tabs first, then fewer tabs in the bar, down to 4. Keeping all but
    /// one gives the same bar as all tabs, so it is left out.
    private var keeps: [Int] {
        [tabs.count] + Array(stride(from: tabs.count - 2, through: 4, by: -1))
    }

    private func compact(_ split: TabOverflow<Tab>) -> some View {
        HStack(spacing: 8) {
            Picker("Section", selection: barBinding(split)) {
                ForEach(split.shown) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if !split.more.isEmpty {
                ContainerDetailMoreMenu(tabs: split.more, selected: split.selectedInMore(selection)) {
                    selection = $0
                }
            }
        }
    }

    private func barBinding(_ split: TabOverflow<Tab>) -> Binding<Tab?> {
        Binding(
            get: { split.barSelection(selection) },
            set: { if let tab = $0 { selection = tab } }
        )
    }
}

/// The menu with the tabs that do not fit. Its title is the selected tab, so
/// the selection is not shown by color only.
private struct ContainerDetailMoreMenu: View {
    let tabs: [ContainerDetailView.DetailTab]
    let selected: ContainerDetailView.DetailTab?
    let select: (ContainerDetailView.DetailTab) -> Void

    var body: some View {
        Menu {
            ForEach(tabs) { tab in
                Toggle(tab.title, isOn: Binding(get: { selected == tab }, set: { _ in select(tab) }))
            }
        } label: {
            Text(selected?.title ?? String(localized: "More"))
                .fontWeight(selected == nil ? .regular : .semibold)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .accessibilityLabel(Text("More Sections"))
        .accessibilityValue(selected.map { Text($0.title) } ?? Text(verbatim: ""))
    }
}
