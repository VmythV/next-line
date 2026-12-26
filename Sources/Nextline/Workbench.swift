import SwiftUI

// Command Line Tools 27 ships the State wrapper without the SwiftUIMacros plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>

extension NSColor {
    static let sea = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.42, green: 0.86, blue: 0.75, alpha: 1)
            : NSColor(srgbRed: 0.02, green: 0.46, blue: 0.39, alpha: 1)
    }
}

extension Color {
    static let sea = Color(nsColor: .sea)
    static let panel = Color(nsColor: .textBackgroundColor)
    static let hairline = Color.primary.opacity(0.095)
}

struct ThemePicker: View {
    @Binding var theme: AppTheme

    var body: some View {
        Picker("外观", selection: $theme) {
            Label("跟随系统", systemImage: "circle.lefthalf.filled").tag(AppTheme.system)
            Label("浅色 Light", systemImage: "sun.max").tag(AppTheme.light)
            Label("深色 Dark", systemImage: "moon").tag(AppTheme.dark)
        }.pickerStyle(.inline)
    }
}

struct Glyph: View {
    let name: String
    let label: String
    var size: CGFloat = 13
    var action: () -> Void
    @ViewState private var hover = false
    init(_ name: String, _ label: String, size: CGFloat = 13, action: @escaping () -> Void) {
        self.name = name
        self.label = label
        self.size = size
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: size, weight: .medium))
                .frame(width: 26, height: 26)
                .background(hover ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).onHover { hover = $0 }
    }
}

struct ClearSearch: View {
    @Binding var text: String
    @FocusState.Binding var focused: Bool
    var label = "清空搜索"

    var body: some View {
        // Keep the field's frame stable when the clear button appears.
        Glyph("xmark.circle.fill", label, size: 12) {
            text = ""
            focused = true
        }
        .foregroundStyle(.secondary)
        .opacity(text.isEmpty ? 0 : 1)
        .disabled(text.isEmpty).accessibilityHidden(text.isEmpty)
    }
}

struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 27)).foregroundStyle(Color.sea)
                    .frame(width: 54, height: 54)
                    .background(Color.sea.opacity(0.085), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 16, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                actions().padding(.top, 6)
            }.padding(.vertical, 14)
            VStack(spacing: 8) {
                Text(title).font(.headline)
                actions()
            }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).frame(height: 31)
            .foregroundStyle(Color.panel).background(Color.sea, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct Grip: View {
    var horizontal = false
    var adjust: (CGFloat) -> Void
    @ViewState private var previous: CGFloat = 0
    @ViewState private var hover = false
    var body: some View {
        Rectangle().fill(hover ? Color.sea : Color.hairline)
            .frame(width: horizontal ? nil : 1, height: horizontal ? 1 : nil)
            .overlay {
                Rectangle().fill(Color.clear).frame(width: horizontal ? nil : 7, height: horizontal ? 7 : nil)
                    .contentShape(Rectangle())
                    .onHover { on in
                        hover = on
                        if on { (horizontal ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() }
                        else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                        let change = horizontal ? value.translation.height : value.translation.width
                        adjust(change - previous)
                        previous = change
                    }.onEnded { _ in previous = 0 })
            }
            .zIndex(2)
    }
}

struct Workbench: View {
    @Bindable var workspace: Workspace
    @ViewState private var destination: OverviewDestination?
    @AppStorage("leftWidth") private var left = 214.0
    @AppStorage("rightWidth") private var right = 352.0
    @AppStorage("gitHeight") private var bottom = 284.0
    private var space: Space { workspace.selected }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let showLeft = !workspace.focusMode && !workspace.sidebarHidden && (w >= 1040 || workspace.inspectorHidden)
            let showRight = !workspace.focusMode && !workspace.inspectorHidden
            let covered = space.gitCoversTerminal && !workspace.focusMode
            let inspectorWidth = min(right, max(278, w - (showLeft ? left : 0) - 420))
            let maxDockHeight = max(185, geometry.size.height - (space.editingInspector ? 480 : 300))
            VStack(spacing: 0) {
                topBar(showLeft, showRight)
                Divider()
                HStack(spacing: 0) {
                    if showLeft {
                        ProjectList(workspace: workspace).frame(width: left)
                        Grip { left = min(314, max(175, left + $0)) }
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            TerminalPanel(space: space, workspace: workspace).id(space.id)
                            if showRight {
                                Grip { right = min(510, max(288, right - $0)) }
                                if space.editor == nil {
                                    Notebook(space: space).id(space.id).frame(width: inspectorWidth)
                                } else {
                                    Color.panel.frame(width: inspectorWidth)
                                }
                            }
                        }
                        .overlay(alignment: .trailing) {
                            if showRight, let editor = space.editor {
                                EditorView(editor: editor, space: space)
                                    .frame(width: space.canvasOpen ? nil : inspectorWidth)
                                    .frame(maxWidth: space.canvasOpen ? .infinity : inspectorWidth, maxHeight: .infinity)
                                    .background(Color.panel)
                                    .id(editor.entry.id)
                            }
                        }
                        .frame(minHeight: 0, maxHeight: covered ? 0 : .infinity, alignment: .top)
                        .clipped()
                        .disabled(covered).accessibilityHidden(covered)
                        if !workspace.focusMode {
                            if space.gitShowing(geometry.size.height) && !workspace.gitFloating {
                                if !space.git.enlarged {
                                    Grip(horizontal: true) { bottom = max(185, min(maxDockHeight, bottom - $0)) }
                                }
                                GitTool(space: space).id(space.id)
                                    .frame(height: space.git.enlarged ? nil : min(bottom, maxDockHeight))
                            }
                            GitStrip(space: space)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let message = space.message {
                    Text(message).font(.callout).lineLimit(3).padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                        .shadow(color: .black.opacity(0.14), radius: 9, y: 3)
                        .padding(.bottom, 44).onTapGesture { space.message = nil }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Color.sea)
        .transaction { if workspace.conservingPower { $0.disablesAnimations = true } }
        .sheet(item: $workspace.overview, onDismiss: {
            if let destination {
                self.destination = nil
                workspace.reveal(destination.item, from: destination.query)
            }
        }) { query in
            Overview(workspace: workspace, destination: $destination, query: query)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            workspace.backup()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            workspace.conservingPower = ProcessInfo.processInfo.shouldConservePower
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            workspace.conservingPower = ProcessInfo.processInfo.shouldConservePower
        }
    }

    private func topBar(_ showLeft: Bool, _ showRight: Bool) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "terminal.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.sea)
                Text("Nextline").font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
            }
            .frame(width: max(98, (showLeft ? left : 205) - 100))
            Glyph("sidebar.left", "显示或隐藏项目栏") {
                if showLeft { workspace.sidebarHidden = true }
                else { workspace.showProjects() }
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            Image(systemName: space.project.isHome ? "house" : "folder")
                .foregroundStyle(.secondary)
            Text(space.project.name).font(.system(size: 13, weight: .semibold))
                .truncationMode(.middle).help(space.project.name)
            if !space.project.isHome {
                Text(space.project.directory.shortPath).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(minWidth: 110, alignment: .leading)
                    .layoutPriority(-1).help(space.project.path)
            }
            Spacer()
            Button { workspace.newRecord(.draft) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb")
                    Text("记灵感").fontWeight(.medium)
                    Text("⌘N").font(.system(size: 11)).foregroundStyle(.secondary)
                }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 26)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help("记录灵感  ⌘N")
            Menu {
                ThemePicker(theme: $workspace.theme)
            } label: {
                Image(systemName: "circle.lefthalf.filled").frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
            .help("切换外观").accessibilityLabel("切换外观")
            Glyph(workspace.focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "专注模式  ⇧⌘F") {
                workspace.toggleFocusMode()
            }
            Glyph("sidebar.right", "显示或隐藏任务与灵感") {
                if workspace.focusMode { workspace.focusMode = false; workspace.inspectorHidden = false }
                else { workspace.collapseInspector() }
            }
        }
        .lineLimit(1).padding(.leading, 84).padding(.trailing, 13).frame(height: 49)
    }
}
