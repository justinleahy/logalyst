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

/// A list beside its detail, in equal halves, on a wide screen; the list pushing the detail everywhere else.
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

    /// Half the width, so the two panes read as two phone screens side by side rather than a sidebar and its
    /// detail. (iPhone Duo's inner display is two phone-width halves, less the floating tab bar.)
    private var sidebarWidth: CGFloat {
        (width / 2).rounded(.down)
    }

    var body: some View {
        if isWideLayout {
            HStack(spacing: 0) {
                // Each stack hands its content the floating tab bar's inset even when the stack isn't beside the
                // bar, so the pane on the far side would lose 84 points for nothing. The stack beside the bar
                // extends under it and keeps that inset on its outer edge; only the inner edges are ignored here.
                NavigationStack {
                    sidebar()
                        .ignoresSafeArea(.container, edges: .trailing)
                        // Two compact bars read as two phone screens, and the large title would truncate beside
                        // the bar's inset.
                        .navigationBarTitleDisplayMode(.inline)
                }
                .frame(width: sidebarWidth)
                Divider().ignoresSafeArea()
                NavigationStack {
                    Group {
                        if let selection {
                            detail(selection)
                        } else {
                            placeholder()
                        }
                    }
                    .ignoresSafeArea(.container, edges: .leading)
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

/// A date and time picker that puts its label above the controls when the row is too narrow for them side by
/// side, such as in one of iPhone Duo's panes, instead of letting them overflow. (The compact picker claims to
/// fit any width and then draws past it, so `ViewThatFits` can't tell; this measures the row instead.)
struct FittedDatePicker: View {
    let title: String
    @Binding var selection: Date
    var range: ClosedRange<Date> = .distantPast ... .distantFuture
    @State private var width: CGFloat = 0

    /// A row narrower than this can't hold the label and both pickers; the narrowest iPhones' rows are wider.
    private static let minimumWidthBeside: CGFloat = 290

    var body: some View {
        Group {
            if width < Self.minimumWidthBeside {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                    DatePicker(title, selection: $selection, in: range)
                        .labelsHidden()
                }
            } else {
                DatePicker(title, selection: $selection, in: range)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

