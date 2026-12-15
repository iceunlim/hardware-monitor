import SwiftUI
import AppKit

struct CardMenuOption {
    let id: String
    let title: String
    let isSelected: Bool
    let action: () -> Void
}

enum CardMenuEntry {
    case option(CardMenuOption)
    case separator(String)
}

/// Shared card header with an adjacent chevron and an `SF Mono`-styled native
/// `NSMenu` dropdown so every switchable card looks and behaves identically.
struct CardHeaderMenu: View {
    let title: String
    let systemImage: String
    let tint: Color
    var showsMenu: Bool = true
    let entries: [CardMenuEntry]

    @State private var anchor = MenuAnchorRef()

    var body: some View {
        if showsMenu && !entries.isEmpty {
            HStack(spacing: 0) {
                Button(action: popUpMenu) {
                    HStack(spacing: 5) {
                        Image(systemName: systemImage)
                            .font(.system(size: TypeScale.body, weight: .semibold))
                            .foregroundStyle(tint)
                        Text(title)
                            .font(.mono(TypeScale.title, .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: TypeScale.micro, weight: .bold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(MenuAnchorView(anchor: anchor))
                Spacer(minLength: 0)
            }
        } else {
            CardHeader(title: title, systemImage: systemImage, tint: tint)
        }
    }

    private func popUpMenu() {
        guard let view = anchor.view else { return }

        let menu = NSMenu()
        menu.autoenablesItems = false

        var actions: [() -> Void] = []
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .option(let option):
                let index = actions.count
                actions.append(option.action)
                let item = NSMenuItem(
                    title: option.title,
                    action: #selector(MenuActionProxy.invoke(_:)),
                    keyEquivalent: ""
                )
                item.tag = index
                item.state = option.isSelected ? .on : .off
                let weight: NSFont.Weight = option.isSelected ? .medium : .regular
                item.applyMonoStyle(weight: weight)
                menu.addItem(item)
            }
        }

        let proxy = MenuActionProxy(actions: actions)
        for item in menu.items where item.action != nil {
            item.target = proxy
        }
        anchor.activeProxy = proxy

        let origin = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
        menu.popUp(positioning: nil, at: origin, in: view)
        anchor.activeProxy = nil
    }
}

@MainActor
private final class MenuAnchorRef {
    weak var view: NSView?
    var activeProxy: MenuActionProxy?
}

@MainActor
private final class MenuActionProxy: NSObject {
    private let actions: [() -> Void]

    init(actions: [() -> Void]) {
        self.actions = actions
    }

    @objc func invoke(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0, idx < actions.count else { return }
        actions[idx]()
    }
}

private final class NonHitTestView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchorRef

    func makeNSView(context: Context) -> NSView {
        let view = NonHitTestView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

extension NSMenuItem {
    /// Applies the panel's `SF Mono` font without overriding text color so
    /// AppKit keeps automatic light/dark and hover highlight inversion.
    func applyMonoStyle(size: CGFloat = TypeScale.title, weight: NSFont.Weight = .regular) {
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: weight)]
        )
    }
}
