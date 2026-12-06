import Observation
import SwiftUI

/// Unified horizontal capsule segment strip matching HomeView typography, pill sizing, and Liquid Glass chrome.
public struct FloatingTabStrip<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public var badgeProvider: ((Item) -> Int)?
    public var badgeRevision: Int
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        badgeProvider: ((Item) -> Int)? = nil,
        badgeRevision: Int = 0,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.badgeProvider = badgeProvider
        self.badgeRevision = badgeRevision
        self.onSelect = onSelect
        self.onReselect = onReselect
    }

    public var body: some View {
        let _ = badgeRevision
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LegacyGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            let isSelected = (selection?.id == item.id)
                            let unreadCount = badgeProvider?(item) ?? 0
                            Button {
                                if isSelected {
                                    onReselect?(item)
                                } else {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        onSelect(item)
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(titleProvider(item))
                                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                    if unreadCount > 0 {
                                        Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                            .font(.caption2.weight(.bold))
                                            .monospacedDigit()
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.red, in: Capsule())
                                            .foregroundStyle(.white)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .contentShape(Capsule())
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .legacyGlass(.regular.interactive(), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Capsule())
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .onChange(of: selection?.id) { _, newID in
                guard let newID else { return }
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }
}


/// Native top-bar horizontal category strip designed for `ToolbarItem(placement: .topBarLeading)`.
/// Relies on the system iOS 26 navigation bar glass platter for native morphing transitions across Push/Pop.
public struct ToolbarCategoryStrip<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public var badgeProvider: ((Item) -> Int)?
    public var badgeRevision: Int
    public var maxWidth: CGFloat
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?

    @Namespace private var pillNamespace
    @State private var measuredContentWidth: CGFloat = 0

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        badgeProvider: ((Item) -> Int)? = nil,
        badgeRevision: Int = 0,
        maxWidth: CGFloat = 256,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.badgeProvider = badgeProvider
        self.badgeRevision = badgeRevision
        self.maxWidth = maxWidth
        self.onSelect = onSelect
        self.onReselect = onReselect
    }

    public var body: some View {
        let _ = badgeRevision
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(items) { item in
                        let isSelected = (selection?.id == item.id)
                        let unreadCount = badgeProvider?(item) ?? 0
                        Button {
                            if isSelected {
                                onReselect?(item)
                            } else {
                                withAnimation(.snappy(duration: 0.24)) {
                                    onSelect(item)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(titleProvider(item))
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color(uiColor: .label) : Color(uiColor: .secondaryLabel))
                                    .lineLimit(1)
                                    .fixedSize()
                                if unreadCount > 0 {
                                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                        .font(.caption2.weight(.bold))
                                        .monospacedDigit()
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.red, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.12))
                                        .matchedGeometryEffect(id: "toolbar-cat-pill", in: pillNamespace)
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 2)
                .animation(.snappy(duration: 0.24), value: selection?.id)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.width
                } action: { _, newWidth in
                    if abs(newWidth - measuredContentWidth) > 0.5 {
                        measuredContentWidth = newWidth
                    }
                }
            }
            .frame(
                width: measuredContentWidth > 0 ? min(max(measuredContentWidth, 64), maxWidth) : maxWidth,
                height: 36
            )
            .clipShape(Capsule())
            .onAppear {
                if let id = selection?.id {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: selection?.id) { _, newID in
                guard let newID else { return }
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }
}

/// Compact circular avatar + two-line metadata + capsule follow button for collapsed navigation toolbars.
/// Uses positive internal padding so all elements remain strictly inside the iOS 26 UINavigationBar capsule platter.
public struct CollapsedNavEntityToolbar: ToolbarContent {
    public let avatarURL: String
    public let primaryLine: String
    public let secondaryLine: String
    public let isFollowed: Bool
    public let showFollowButton: Bool
    public let isDisabled: Bool
    public let fallbackSystemImage: String
    public let fallbackTint: Color
    public let onTapAvatar: () -> Void
    public let onTapFollow: () -> Void

    public init(
        avatarURL: String,
        primaryLine: String = "",
        secondaryLine: String = "",
        isFollowed: Bool,
        showFollowButton: Bool,
        isDisabled: Bool = false,
        fallbackSystemImage: String = "person.fill",
        fallbackTint: Color = .accentColor,
        onTapAvatar: @escaping () -> Void,
        onTapFollow: @escaping () -> Void
    ) {
        self.avatarURL = avatarURL
        self.primaryLine = primaryLine
        self.secondaryLine = secondaryLine
        self.isFollowed = isFollowed
        self.showFollowButton = showFollowButton
        self.isDisabled = isDisabled
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
        self.onTapAvatar = onTapAvatar
        self.onTapFollow = onTapFollow
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 6) {
                Button(action: onTapAvatar) {
                    HStack(spacing: 6) {
                        AvatarView(
                            url: avatarURL,
                            size: 24,
                            fallbackSystemImage: fallbackSystemImage,
                            fallbackTint: fallbackTint
                        )

                        if !primaryLine.isEmpty || !secondaryLine.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                if !primaryLine.isEmpty {
                                    Text(primaryLine)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color(uiColor: .label))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                if !secondaryLine.isEmpty {
                                    Text(secondaryLine)
                                        .font(.system(size: 10.5, weight: .regular))
                                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: 165, minHeight: 24, maxHeight: 24, alignment: .leading)
                            .clipped()
                            .layoutPriority(1)
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tint(.primary)
                .accessibilityLabel("回到顶部")

                if showFollowButton {
                    Button(action: onTapFollow) {
                        Text(isFollowed ? "已关注" : "关注")
                            .font(.system(size: 11.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .foregroundStyle(isFollowed ? Color(uiColor: .label) : Color.white)
                            .background(
                                isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isFollowed
                                            ? Color(uiColor: .separator).opacity(0.45)
                                            : Color.white.opacity(0.28),
                                        lineWidth: 0.8
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .accessibilityLabel(isFollowed ? "取消关注" : "关注")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
    }
}

/// Coordinates high-frequency vertical scroll offsets for tabbed detail pages with a collapsible header.
/// Isolates `scrollOffset` inside an `@Observable` object so parent views and feed lists never re-evaluate while dragging.
@MainActor
@Observable
public final class EntityHeaderScrollCoordinator<TabKey: Hashable> {
    public static var defaultPinnedTopClearance: CGFloat { 0 }

    /// Active tab's vertical scroll offset. Read ONLY inside `PinnedEntityHeaderOverlay` transforms.
    public var scrollOffset: CGFloat = 0

    /// Measured unscaled height of the header card.
    public var headerHeight: CGFloat

    /// Measured height of the horizontal category strip.
    public var stripHeight: CGFloat

    /// Discrete collapsed flag with hysteresis for top-bar `CollapsedNavEntityToolbar`.
    public private(set) var isNavCollapsed: Bool = false

    /// Tabs that have been entered and should keep their `ScrollView` mounted to preserve scroll position.
    public var visitedTabs: Set<TabKey> = []

    @ObservationIgnored
    private var offsetsByTab: [TabKey: CGFloat] = [:]

    @ObservationIgnored
    private var activeTab: TabKey?

    public init(
        initialHeaderHeight: CGFloat = 100,
        initialStripHeight: CGFloat = 52
    ) {
        self.headerHeight = initialHeaderHeight
        self.stripHeight = initialStripHeight
    }

    public func activateInitialTab(_ tab: TabKey) {
        visitedTabs.insert(tab)
        if activeTab == nil {
            activeTab = tab
        }
    }

    public func isTabMounted(_ tab: TabKey, index: Int, activeIndex: Int) -> Bool {
        visitedTabs.contains(tab) || abs(index - activeIndex) <= 1
    }

    public func evictTab(_ tab: TabKey) {
        visitedTabs.remove(tab)
    }

    public func topSpacerHeight(hasHeader: Bool = true, hasStrip: Bool = true) -> CGFloat {
        let clearance = hasHeader ? 0 : Self.defaultPinnedTopClearance
        let stripSpace = hasStrip ? max(stripHeight, 52) : 10
        return (hasHeader ? headerHeight : 0) + clearance + stripSpace
    }

    public func updateHeaderHeight(_ height: CGFloat, hasHeader: Bool) {
        guard hasHeader else {
            if headerHeight != 0 {
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    headerHeight = 0
                    updateNavCollapsed(for: scrollOffset, animated: false)
                }
            }
            return
        }
        guard height > 1, abs(height - headerHeight) > 0.5 else { return }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            headerHeight = height
            updateNavCollapsed(for: scrollOffset, animated: false)
        }
    }

    public func updateStripHeight(_ height: CGFloat) {
        let clamped = max(0, height)
        guard abs(clamped - stripHeight) > 0.5 else { return }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            stripHeight = clamped
        }
    }

    public func recordScrollOffset(_ newOffset: CGFloat, for tab: TabKey) {
        offsetsByTab[tab] = newOffset
        guard tab == activeTab else { return }
        let collapseLimit = max(headerHeight + 24, 160)
        if newOffset <= collapseLimit || scrollOffset <= collapseLimit {
            if abs(newOffset - scrollOffset) > 0.5 || (newOffset <= 0 && scrollOffset > 0) {
                scrollOffset = newOffset
            }
        }
        updateNavCollapsed(for: newOffset, animated: true)
    }

    public func switchToTab(_ tab: TabKey) {
        visitedTabs.insert(tab)
        guard activeTab != tab else { return }
        activeTab = tab
        let saved = offsetsByTab[tab] ?? 0
        let collapseLimit = max(headerHeight + 24, 160)
        let visualTarget = saved > collapseLimit ? collapseLimit : saved
        withAnimation(.snappy(duration: 0.24)) {
            scrollOffset = visualTarget
            updateNavCollapsed(for: saved, animated: false)
        }
    }

    private func updateNavCollapsed(for offset: CGFloat, animated: Bool) {
        guard headerHeight > 1 else {
            if isNavCollapsed {
                if animated {
                    withAnimation(.snappy(duration: 0.22)) {
                        isNavCollapsed = false
                    }
                } else {
                    isNavCollapsed = false
                }
            }
            return
        }
        let distance = max(1, headerHeight - Self.defaultPinnedTopClearance)
        let nextCollapsed: Bool
        if !isNavCollapsed && offset >= distance * 0.56 {
            nextCollapsed = true
        } else if isNavCollapsed && offset <= distance * 0.44 {
            nextCollapsed = false
        } else {
            return
        }
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                isNavCollapsed = nextCollapsed
            }
        } else {
            isNavCollapsed = nextCollapsed
        }
    }
}

private struct EntityHeaderFadeModifier<TabKey: Hashable>: ViewModifier {
    let coordinator: EntityHeaderScrollCoordinator<TabKey>
    let hasHeader: Bool
    let pinnedTopClearance: CGFloat

    func body(content: Content) -> some View {
        let distance = hasHeader ? max(1, coordinator.headerHeight - pinnedTopClearance) : 1
        let progress = min(1, max(0, coordinator.scrollOffset / distance))
        let fadeT = min(1, max(0, progress / 0.58))
        let smoothFade = fadeT * fadeT * (3 - 2 * fadeT)
        let opacity = Double(1 - smoothFade)
        let scale = 1 - 0.03 * progress

        content
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
            .allowsHitTesting(progress < 0.50)
    }
}

private struct EntityHeaderCollapseOffsetModifier<TabKey: Hashable>: ViewModifier {
    let coordinator: EntityHeaderScrollCoordinator<TabKey>
    let hasHeader: Bool
    let pinnedTopClearance: CGFloat

    func body(content: Content) -> some View {
        let maxCollapse = hasHeader ? max(0, coordinator.headerHeight - pinnedTopClearance) : 0
        let collapseOffset = coordinator.scrollOffset < 0
            ? coordinator.scrollOffset
            : min(maxCollapse, coordinator.scrollOffset)
        let baseY: CGFloat = hasHeader ? 0 : pinnedTopClearance

        content
            .offset(y: baseY - collapseOffset)
    }
}

public struct PinnedEntityHeaderOverlay<TabKey: Hashable, Header: View, TabStrip: View>: View {
    public let coordinator: EntityHeaderScrollCoordinator<TabKey>
    public let hasHeader: Bool
    public let pinnedTopClearance: CGFloat
    @ViewBuilder public let header: Header
    @ViewBuilder public let tabStrip: TabStrip

    public init(
        coordinator: EntityHeaderScrollCoordinator<TabKey>,
        hasHeader: Bool = true,
        pinnedTopClearance: CGFloat = EntityHeaderScrollCoordinator<TabKey>.defaultPinnedTopClearance,
        @ViewBuilder header: () -> Header,
        @ViewBuilder tabStrip: () -> TabStrip
    ) {
        self.coordinator = coordinator
        self.hasHeader = hasHeader
        self.pinnedTopClearance = pinnedTopClearance
        self.header = header()
        self.tabStrip = tabStrip()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if hasHeader {
                header
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    coordinator.updateHeaderHeight(geo.size.height, hasHeader: true)
                                }
                                .onChange(of: geo.size.height) { _, h in
                                    coordinator.updateHeaderHeight(h, hasHeader: true)
                                }
                        }
                    }
                    .modifier(EntityHeaderFadeModifier(
                        coordinator: coordinator,
                        hasHeader: hasHeader,
                        pinnedTopClearance: pinnedTopClearance
                    ))
            } else {
                Color.clear
                    .frame(height: 0)
                    .onAppear {
                        coordinator.updateHeaderHeight(0, hasHeader: false)
                    }
            }

            tabStrip
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                coordinator.updateStripHeight(geo.size.height)
                            }
                            .onChange(of: geo.size.height) { _, h in
                                coordinator.updateStripHeight(h)
                            }
                    }
                }
        }
        .modifier(EntityHeaderCollapseOffsetModifier(
            coordinator: coordinator,
            hasHeader: hasHeader,
            pinnedTopClearance: pinnedTopClearance
        ))
    }
}

public struct HorizontalPagerGeometry: Equatable, Sendable {
    public let containerWidth: CGFloat
    public let contentWidth: CGFloat
    public let offsetX: CGFloat

    public init(containerWidth: CGFloat, contentWidth: CGFloat, offsetX: CGFloat) {
        self.containerWidth = containerWidth
        self.contentWidth = contentWidth
        self.offsetX = offsetX
    }
}

/// Prevents SwiftUI `ScrollView(.horizontal)` `.scrollPosition(id:)` from snapping an initially non-first
/// default tab back to index 0 on first layout, and aligns the pager immediately without animation.
@MainActor
@Observable
public final class HorizontalPagerAligner {
    public var pendingTabID: String?
    @ObservationIgnored
    private var didAttemptResync = false

    public init() {}

    public func expectInitialTab(_ targetID: String?, firstTabID: String?) {
        if let targetID, let firstTabID, targetID != firstTabID {
            pendingTabID = targetID
            didAttemptResync = false
        } else {
            pendingTabID = nil
            didAttemptResync = false
        }
    }

    public func clear() {
        pendingTabID = nil
        didAttemptResync = false
    }

    public func shouldIgnoreScrolledChange(_ newID: String?) -> Bool {
        if let pending = pendingTabID, newID != pending {
            return true
        }
        pendingTabID = nil
        return false
    }

    public func syncIfNeeded(
        geometry: HorizontalPagerGeometry,
        tabIDs: [String],
        proxy: ScrollViewProxy,
        setScrolledID: @escaping @MainActor (String?) -> Void
    ) {
        guard let targetID = pendingTabID,
              geometry.containerWidth > 0,
              let targetIndex = tabIDs.firstIndex(of: targetID) else { return }
        let expectedX = CGFloat(targetIndex) * geometry.containerWidth
        guard geometry.contentWidth >= expectedX + geometry.containerWidth - 2 else { return }
        if abs(geometry.offsetX - expectedX) <= 2 {
            pendingTabID = nil
            return
        }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(targetID, anchor: .leading)
        }
        guard !didAttemptResync else { return }
        didAttemptResync = true
        Task { @MainActor [weak self] in
            var resetTx = Transaction(animation: nil)
            resetTx.disablesAnimations = true
            withTransaction(resetTx) {
                if self?.pendingTabID == targetID {
                    setScrolledID(nil)
                }
            }
            await Task.yield()
            guard let self, self.pendingTabID == targetID else { return }
            var jumpTx = Transaction(animation: nil)
            jumpTx.disablesAnimations = true
            withTransaction(jumpTx) {
                setScrolledID(targetID)
                proxy.scrollTo(targetID, anchor: .leading)
            }
            try? await Task.sleep(for: .milliseconds(350))
            if self.pendingTabID == targetID {
                self.pendingTabID = nil
            }
        }
    }
}

/// Explicitly binds the active vertical UIScrollView to its NavigationStack child UIViewController's
/// `setContentScrollView(_:for: .bottom)` so iOS 26 `.tabBarMinimizeBehavior(.onScrollDown)`
/// always tracks the currently active tab's vertical scroll view.
public struct ActiveContentScrollViewBinder: UIViewControllerRepresentable {
    public let isActive: Bool

    public init(isActive: Bool) {
        self.isActive = isActive
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIViewController(context: Context) -> BinderViewController {
        let controller = BinderViewController()
        controller.onLayoutOrAppear = { [weak coordinator = context.coordinator, weak controller] in
            guard let controller else { return }
            coordinator?.sync(from: controller, isActive: isActive)
        }
        return controller
    }

    public func updateUIViewController(_ uiViewController: BinderViewController, context: Context) {
        uiViewController.onLayoutOrAppear = { [weak coordinator = context.coordinator, weak uiViewController] in
            guard let uiViewController else { return }
            coordinator?.sync(from: uiViewController, isActive: isActive)
        }
        context.coordinator.sync(from: uiViewController, isActive: isActive)
    }

    @MainActor
    public final class Coordinator {
        func sync(from vc: UIViewController, isActive: Bool) {
            guard let scrollView = enclosingVerticalScrollView(for: vc.view) else { return }
            scrollView.scrollsToTop = isActive

            if isActive, let navChild = enclosingNavigationChild(for: vc) {
                if navChild.contentScrollView(for: .bottom) !== scrollView {
                    navChild.setContentScrollView(scrollView, for: .bottom)
                }
            }
        }

        private func enclosingVerticalScrollView(for view: UIView?) -> UIScrollView? {
            var current = view?.superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    return sv
                }
                current = candidate.superview
            }
            return nil
        }

        private func enclosingNavigationChild(for vc: UIViewController) -> UIViewController? {
            var current: UIViewController? = vc
            while let candidate = current {
                if candidate.parent is UINavigationController {
                    return candidate
                }
                current = candidate.parent
            }
            return nil
        }
    }

    public final class BinderViewController: UIViewController {
        var onLayoutOrAppear: (@MainActor () -> Void)?

        public override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        public override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onLayoutOrAppear?()
        }

        public override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            onLayoutOrAppear?()
        }
    }
}
