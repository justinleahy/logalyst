import SwiftUI

/// Whether the screen is wide enough to show two panes side by side, like iPhone Duo's unfolded inner display.
///
/// iOS still reports a compact width there, so `NavigationSplitView` collapses to a single stack. Deciding from
/// the measured width instead gives those screens a list beside its detail, while every other iPhone keeps the
/// stack it had.
extension EnvironmentValues {
    @Entry var isWideLayout = false
}

extension View {
    /// Measures this view and tells everything inside it whether to lay out for a wide screen.
    func detectsWideLayout() -> some View {
        modifier(WideLayoutDetector())
    }
}

private struct WideLayoutDetector: ViewModifier {
    /// Narrower than this and two panes would each be cramped, so one at a time is better. iPhone Duo's inner
    /// display leaves the tabs about 594 points beside its floating tab bar; folded, or any iPhone upright, is
    /// well under this.
    static let minimumWidth: CGFloat = 540
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // At accessibility text sizes, even a wide screen only fits one pane of readable text.
            .environment(\.isWideLayout, width >= Self.minimumWidth && !dynamicTypeSize.isAccessibilitySize)
    }
}

/// A list beside its detail on a wide screen; the list pushing the detail everywhere else.
///
/// `selection` drives both: a row sets it, and clearing it (such as after a save) shows the placeholder again
/// or pops the detail. Rows are made with `SidebarLink`.
struct SidebarDetailView<Selection: Hashable, Sidebar: View, Detail: View, Placeholder: View>: View {
    @Binding var selection: Selection?
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var detail: (Selection) -> Detail
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.isWideLayout) private var isWideLayout
    @State private var width: CGFloat = 0

    /// Enough for the list's icons and names, leaving the detail form the larger share.
    private var sidebarWidth: CGFloat {
        min(max(width * 0.42, 240), 320)
    }

    var body: some View {
        if isWideLayout {
            HStack(spacing: 0) {
                NavigationStack { sidebar() }
                    .frame(width: sidebarWidth)
                Divider().ignoresSafeArea()
                NavigationStack {
                    if let selection {
                        detail(selection)
                    } else {
                        placeholder()
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        } else {
            NavigationStack(path: path) {
                sidebar().navigationDestination(for: Selection.self) { detail($0) }
            }
        }
    }

    /// The stack shows the selection, if any; going back clears it.
    private var path: Binding<[Selection]> {
        Binding {
            selection.map { [$0] } ?? []
        } set: { path in
            selection = path.last
        }
    }
}

/// A row in a `SidebarDetailView` list: a navigation link in a stack, or a button that stays highlighted while
/// its detail shows beside it.
struct SidebarLink<Value: Hashable, Label: View>: View {
    let value: Value
    @Binding var selection: Value?
    @ViewBuilder var label: () -> Label
    @Environment(\.isWideLayout) private var isWideLayout

    var body: some View {
        if isWideLayout {
            let isSelected = selection == value
            Button {
                selection = value
            } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(isSelected ? Color.accentColor.opacity(0.15) : nil)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            NavigationLink(value: value) { label() }
        }
    }
}

/// Two independently scrolling lists side by side on a wide screen; one list everywhere else.
struct ColumnsView<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.isWideLayout) private var isWideLayout

    var body: some View {
        if isWideLayout {
            HStack(spacing: 0) {
                List { leading() }
                Divider().ignoresSafeArea()
                List { trailing() }
            }
        } else {
            List {
                leading()
                trailing()
            }
        }
    }
}
