import CoolapkKit
import SwiftUI

public struct HomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Namespace private var fallbackNamespace
    @State private var viewModel = HomeFeedViewModel()
    @State private var selectedDisplayTab: HomeDisplayTab = .builtin(.feed)
    @State private var scrolledDisplayTab: HomeDisplayTab? = .builtin(.feed)
    @State private var showTabEditor = false
    @State private var fabState = HomeFabState()
    @State private var navAvatarSeed = UUID().uuidString

    public init() {}

    public var body: some View {
        let visibleBuiltins = appState.settings.homeTabConfig.visibleTabs
        let visibleServer = appState.settings.homeTabConfig.visibleServerTabs
        let displayTabs: [HomeDisplayTab] = visibleBuiltins.map { .builtin($0) } + visibleServer.map { .server($0) }
        let activeDisplayTab = displayTabs.contains(selectedDisplayTab) ? selectedDisplayTab : .builtin(.feed)

        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(displayTabs) { dTab in
                        Group {
                            switch dTab {
                            case let .builtin(tab):
                                tabContent(for: tab)
                            case let .server(sTab):
                                serverTabContent(for: sTab)
                            }
                        }
                        .containerRelativeFrame(.horizontal)
                        .frame(maxHeight: .infinity)
                        .id(dTab)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledDisplayTab)
            .scrollClipDisabled()
            .c001PageBackground()
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    floatingCategoryStrip(displayTabs: displayTabs, activeTab: activeDisplayTab, proxy: proxy)
                    if case let .builtin(builtinTab) = activeDisplayTab,
                       let subCategories = viewModel.subCategoriesByTab[builtinTab], !subCategories.isEmpty {
                        subCategoryStrip(categories: subCategories, for: builtinTab)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    HomePublishFAB(fabState: fabState) {
                        if appState.accounts.isLoggedIn {
                            appState.composeMode = .newFeed
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .navigationTitle("酷安")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let active = appState.accounts.activeAccount {
                    let avatarURL = appState.currentUserProfile?.avatar ?? active.avatar
                    let avatarID = "home-nav-avatar-\(navAvatarSeed)"
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            appState.push(.user(
                                uid: active.uid,
                                initialUsername: appState.currentUserProfile?.username ?? active.displayName,
                                initialAvatar: avatarURL,
                                transitionID: avatarID
                            ))
                        } label: {
                            AvatarView(url: avatarURL, size: 28)
                                .applyZoomSource(id: avatarID, in: zoomNamespace ?? fallbackNamespace, cornerRadius: 14)
                        }
                        .accessibilityLabel("个人主页")
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            appState.showLoginSheet = true
                        } label: {
                            Image(systemName: "person.crop.circle")
                        }
                        .accessibilityLabel("登录")
                    }
                }

                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showTabEditor = true
                    } label: {
                        Label("编辑分类", systemImage: "slider.horizontal.3")
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        appState.push(.page(link: "/main/headline", title: "头条"))
                    } label: {
                        Label("头条", systemImage: "newspaper")
                    }

                    Button {
                        appState.push(.messages)
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "bell")
                            if appState.hasUnreadMessages {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                    .accessibilityLabel("消息")
                }
            }
            .sheet(isPresented: $showTabEditor) {
                HomeTabsEditorSheet()
            }
            .onChange(of: displayTabs) { _, newTabs in
                if !newTabs.contains(selectedDisplayTab) {
                    let fallback = newTabs.first ?? .builtin(.feed)
                    selectedDisplayTab = fallback
                    scrolledDisplayTab = fallback
                }
            }
            .onChange(of: scrolledDisplayTab) { _, newTab in
                if let newTab, newTab != selectedDisplayTab, displayTabs.contains(newTab) {
                    selectedDisplayTab = newTab
                }
            }
            .onChange(of: activeDisplayTab) { _, newTab in
                appState.homeSelectedDisplayTabID = newTab.id
                if case let .builtin(builtin) = newTab {
                    appState.homeSelectedTab = builtin
                }
                if scrolledDisplayTab != newTab {
                    withAnimation(.snappy(duration: 0.25)) {
                        scrolledDisplayTab = newTab
                    }
                }
                if fabState.isCollapsed {
                    withAnimation(.snappy(duration: 0.22)) {
                        fabState.isCollapsed = false
                    }
                }
                withAnimation(.snappy(duration: 0.25)) {
                    proxy.scrollTo("tab-chip-\(newTab.id)", anchor: .center)
                }
            }
            .onAppear {
                if let savedID = appState.homeSelectedDisplayTabID,
                   let matched = displayTabs.first(where: { $0.id == savedID }) {
                    if selectedDisplayTab != matched {
                        selectedDisplayTab = matched
                        scrolledDisplayTab = matched
                    }
                } else if visibleBuiltins.contains(appState.homeSelectedTab) {
                    let target: HomeDisplayTab = .builtin(appState.homeSelectedTab)
                    if selectedDisplayTab != target {
                        selectedDisplayTab = target
                        scrolledDisplayTab = target
                    }
                }
            }
            .task(id: "\(appState.isSessionBootstrapped)|\(appState.settings.onboardingCompleted)") {
                guard appState.isSessionBootstrapped,
                      appState.settings.onboardingCompleted,
                      !appState.didSyncServerTabsThisLaunch else { return }
                appState.didSyncServerTabsThisLaunch = true
                guard let fetched = try? await API.homeTabChannels(), !fetched.isEmpty else { return }
                var config = appState.settings.homeTabConfig
                config.didAutoFetchServerTabs = true
                let result = HomeTabConfiguration.mergeServerTabs(
                    fetched,
                    into: &config.serverTabs,
                    hiddenIDs: &config.hiddenServerTabIDs,
                    defaultHidden: false
                )
                if result.hasChanges || config != appState.settings.homeTabConfig {
                    appState.settings.homeTabConfig = config
                }
            }
            .task(id: "\(appState.isSessionBootstrapped)|\(appState.settings.onboardingCompleted)|\(appState.sessionVersion)|\(activeDisplayTab.id)") {
                guard appState.isSessionBootstrapped, appState.settings.onboardingCompleted else { return }
                switch activeDisplayTab {
                case let .builtin(tab):
                    await viewModel.loadInitial(tab: tab, appState: appState)
                case let .server(sTab):
                    await viewModel.loadInitialServerTab(sTab, appState: appState)
                }
            }
            .onChange(of: appState.feedRefreshTrigger) { _, _ in
                guard appState.settings.onboardingCompleted else { return }
                Task {
                    switch activeDisplayTab {
                    case let .builtin(tab):
                        await viewModel.loadInitial(tab: tab, appState: appState, force: true)
                    case let .server(sTab):
                        await viewModel.loadInitialServerTab(sTab, appState: appState, force: true)
                    }
                }
            }
            .onChange(of: appState.homeDoubleTapTrigger) { _, _ in
                withAnimation(.snappy) {
                    proxy.scrollTo("home-top-\(activeDisplayTab.id)", anchor: .top)
                    fabState.isCollapsed = false
                }
                Task {
                    switch activeDisplayTab {
                    case let .builtin(tab):
                        await viewModel.loadInitial(tab: tab, appState: appState, force: true)
                    case let .server(sTab):
                        await viewModel.loadInitialServerTab(sTab, appState: appState, force: true)
                    }
                }
            }
        }
    }

    private func preheatUpcomingMedia(in rows: [HomeFeedRow], from index: Int) {
        let upper = min(rows.count, index + 6)
        guard index + 1 < upper else { return }
        var avatarURLs: [String] = []
        var mediaURLs: [String] = []
        for row in rows[(index + 1)..<upper] {
            if case let .feed(feed) = row {
                if !feed.avatar.isEmpty { avatarURLs.append(feed.avatar) }
                if let firstThumb = feed.mediaItems.first?.thumbnailUrl, !firstThumb.isEmpty {
                    mediaURLs.append(firstThumb)
                }
            }
        }
        Task {
            await ImagePipeline.shared.preheat(urls: avatarURLs, maxPixelSize: 240)
            await ImagePipeline.shared.preheat(urls: mediaURLs, maxPixelSize: 960)
        }
    }

    private func subCategoryStrip(categories: [HomeSection], for tab: HomeTabType) -> some View {
        FloatingTabStrip(
            items: categories,
            selection: viewModel.selectedSubCategoryByTab[tab],
            titleProvider: \.title,
            onSelect: { item in
                Task { await viewModel.selectSubCategory(item, for: tab, appState: appState) }
            },
            onReselect: { item in
                Task { await viewModel.selectSubCategory(item, for: tab, appState: appState) }
            }
        )
    }

    private func floatingCategoryStrip(
        displayTabs: [HomeDisplayTab],
        activeTab: HomeDisplayTab,
        proxy: ScrollViewProxy
    ) -> some View {
        FloatingTabStrip(
            items: displayTabs,
            selection: activeTab,
            titleProvider: \.title,
            onSelect: { tab in
                selectedDisplayTab = tab
                scrolledDisplayTab = tab
            },
            onReselect: { tab in
                withAnimation(.snappy) {
                    proxy.scrollTo("home-top-\(tab.id)", anchor: .top)
                    fabState.isCollapsed = false
                }
            }
        )
    }

    @ViewBuilder
    private func tabContent(for tab: HomeTabType) -> some View {
        let rows = viewModel.rowsByTab[tab] ?? []
        let isLoading = viewModel.loadingTabs.contains(tab)
        let hasLoaded = viewModel.loadedTabs.contains(tab)

        if (!hasLoaded || isLoading) && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = viewModel.errorByTab[tab], rows.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("重试") {
                    Task { await viewModel.loadInitial(tab: tab, appState: appState, force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if rows.isEmpty {
            ContentUnavailableView("暂无内容", systemImage: "tray")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("home-top-\(HomeDisplayTab.builtin(tab).id)")
                    LazyVStack(spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    preheatUpcomingMedia(in: rows, from: index)
                                    if index >= rows.count - 4 {
                                        Task { await viewModel.loadMore(tab: tab, appState: appState) }
                                    }
                                }
                        }

                        if viewModel.loadingMoreTabs.contains(tab) {
                            ProgressView()
                                .padding(.vertical, 16)
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { oldOffset, newOffset in
                guard HomeDisplayTab.builtin(tab) == selectedDisplayTab else { return }
                let delta = newOffset - oldOffset
                if newOffset <= 12 {
                    if fabState.isCollapsed { fabState.isCollapsed = false }
                } else if delta > 8 && newOffset > 40 {
                    if !fabState.isCollapsed { fabState.isCollapsed = true }
                } else if delta < -8 {
                    if fabState.isCollapsed { fabState.isCollapsed = false }
                }
            }
            .refreshable {
                await viewModel.loadInitial(tab: tab, appState: appState, force: true)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
    @ViewBuilder
    private func serverTabContent(for tab: ServerHomeTab) -> some View {
        let rows = viewModel.serverRowsByID[tab.id] ?? []
        let isLoading = viewModel.loadingServerTabIDs.contains(tab.id)
        let errorMessage = viewModel.errorByServerTabID[tab.id]

        if isLoading && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, rows.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") {
                    Task { await viewModel.loadInitialServerTab(tab, appState: appState, force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if rows.isEmpty {
            ContentUnavailableView("暂无内容", systemImage: "tray")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("home-top-\(HomeDisplayTab.server(tab).id)")
                    LazyVStack(spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    preheatUpcomingMedia(in: rows, from: index)
                                    if index >= rows.count - 4 {
                                        Task { await viewModel.loadMoreServerTab(tab, appState: appState) }
                                    }
                                }
                        }
                        if viewModel.loadingMoreServerTabIDs.contains(tab.id) {
                            ProgressView()
                                .padding(.vertical, 16)
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { oldOffset, newOffset in
                guard HomeDisplayTab.server(tab) == selectedDisplayTab else { return }
                let delta = newOffset - oldOffset
                if newOffset <= 12 {
                    if fabState.isCollapsed { fabState.isCollapsed = false }
                } else if delta > 8 && newOffset > 40 {
                    if !fabState.isCollapsed { fabState.isCollapsed = true }
                } else if delta < -8 {
                    if fabState.isCollapsed { fabState.isCollapsed = false }
                }
            }
            .refreshable {
                await viewModel.loadInitialServerTab(tab, appState: appState, force: true)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
}

struct HomeTabsEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var draftOrder: [HomeTabType] = []
    @State private var draftHidden: Set<HomeTabType> = []
    @State private var draftServerTabs: [ServerHomeTab] = []
    @State private var draftHiddenServerIDs: Set<String> = []
    @State private var isFetchingServerTabs = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draftOrder) { tab in
                        HStack {
                            Image(systemName: tab == .feed ? "checkmark.circle.fill" : (draftHidden.contains(tab) ? "circle" : "checkmark.circle.fill"))
                                .foregroundStyle(tab == .feed || !draftHidden.contains(tab) ? Color.accentColor : Color.secondary)
                                .onTapGesture {
                                    guard tab != .feed else { return }
                                    if draftHidden.contains(tab) {
                                        draftHidden.remove(tab)
                                    } else {
                                        draftHidden.insert(tab)
                                    }
                                }
                            Text(tab.label)
                            Spacer()
                            if tab == .feed {
                                Text("固定显示")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { indices, newOffset in
                        draftOrder.move(fromOffsets: indices, toOffset: newOffset)
                    }
                } header: {
                    Text("勾选显示分类，拖动右侧手柄调整顺序")
                }

                if !draftServerTabs.isEmpty {
                    Section {
                        ForEach(draftServerTabs) { sTab in
                            let isVisible = !draftHiddenServerIDs.contains(sTab.id)
                            HStack {
                                Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isVisible ? Color.accentColor : Color.secondary)
                                    .onTapGesture {
                                        if draftHiddenServerIDs.contains(sTab.id) {
                                            draftHiddenServerIDs.remove(sTab.id)
                                        } else {
                                            draftHiddenServerIDs.insert(sTab.id)
                                        }
                                    }
                                Text(sTab.title)
                                Spacer()
                                Text("服务端")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onMove { indices, newOffset in
                            draftServerTabs.move(fromOffsets: indices, toOffset: newOffset)
                        }
                        .onDelete { indices in
                            let removedIDs = indices.map { draftServerTabs[$0].id }
                            draftServerTabs.remove(atOffsets: indices)
                            for id in removedIDs { draftHiddenServerIDs.remove(id) }
                        }
                    } header: {
                        Text("服务端获取的分类（可勾选显示与拖动排序）")
                    }
                }

                Section {
                    Button {
                        Task { await fetchServerTabs() }
                    } label: {
                        HStack {
                            Text("手动从服务端获取分类列表")
                            Spacer()
                            if isFetchingServerTabs {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isFetchingServerTabs)

                    Button("恢复默认顺序") {
                        let def = HomeTabConfiguration()
                        draftOrder = def.order
                        draftHidden = def.hidden
                        draftServerTabs = []
                        draftHiddenServerIDs = []
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("编辑主页分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        appState.settings.homeTabConfig = HomeTabConfiguration(
                            order: draftOrder,
                            hidden: draftHidden,
                            serverTabs: draftServerTabs,
                            hiddenServerTabIDs: draftHiddenServerIDs,
                            didAutoFetchServerTabs: appState.settings.homeTabConfig.didAutoFetchServerTabs
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftOrder = appState.settings.homeTabConfig.order
                draftHidden = appState.settings.homeTabConfig.hidden
                draftServerTabs = appState.settings.homeTabConfig.serverTabs
                draftHiddenServerIDs = appState.settings.homeTabConfig.hiddenServerTabIDs
            }
        }
    }
    private func fetchServerTabs() async {
        isFetchingServerTabs = true
        defer { isFetchingServerTabs = false }
        do {
            let fetched = try await API.homeTabChannels()
            let result = HomeTabConfiguration.mergeServerTabs(
                fetched,
                into: &draftServerTabs,
                hiddenIDs: &draftHiddenServerIDs,
                defaultHidden: false
            )
            if result.addedCount > 0 && result.updatedCount > 0 {
                appState.showToast("已新增 \(result.addedCount) 个、更新 \(result.updatedCount) 个服务端分类")
            } else if result.addedCount > 0 {
                appState.showToast("已获取 \(result.addedCount) 个新分类并默认选中")
            } else if result.updatedCount > 0 {
                appState.showToast("已更新 \(result.updatedCount) 个服务端分类")
            } else {
                appState.showToast("当前已是最新，无新增或变化")
            }
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }
}

struct RootTabsEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var draftOrder: [RootTab] = []
    @State private var draftHidden: Set<RootTab> = []

    private func isPinned(_ tab: RootTab) -> Bool {
        RootTabConfiguration.requiredTabs.contains(tab)
    }

    private var currentVisibleCount: Int {
        draftOrder.filter { isPinned($0) || !draftHidden.contains($0) }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draftOrder) { tab in
                        let pinned = isPinned(tab)
                        let isVisible = pinned || !draftHidden.contains(tab)
                        HStack(spacing: 12) {
                            Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isVisible ? Color.accentColor : Color.secondary)
                                .onTapGesture {
                                    guard !pinned else { return }
                                    if draftHidden.contains(tab) {
                                        guard currentVisibleCount < RootTabConfiguration.maxVisibleCount else {
                                            appState.showToast("底部栏最多只能同时选择 5 个入口")
                                            return
                                        }
                                        draftHidden.remove(tab)
                                    } else {
                                        draftHidden.insert(tab)
                                    }
                                }
                            Label(tab.title, systemImage: tab.systemImage)
                            Spacer()
                            if pinned {
                                Text("必选固定")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { indices, newOffset in
                        draftOrder.move(fromOffsets: indices, toOffset: newOffset)
                    }
                } header: {
                    Text("最多选择 5 项（当前已选 \(currentVisibleCount)/\(RootTabConfiguration.maxVisibleCount)），首页/我的/搜索为必选；拖动右侧手柄调整顺序")
                }

                Section {
                    Button("恢复默认底部栏布局") {
                        let def = RootTabConfiguration()
                        draftOrder = def.order
                        draftHidden = def.hidden
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("编辑底部导航栏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        appState.settings.rootTabConfig = RootTabConfiguration(order: draftOrder, hidden: draftHidden)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftOrder = appState.settings.rootTabConfig.order
                draftHidden = appState.settings.rootTabConfig.hidden
            }
        }
    }
}

@MainActor
@Observable
private final class HomeFabState {
    var isCollapsed = false
}

private struct HomePublishFAB: View {
    let fabState: HomeFabState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: fabState.isCollapsed ? 0 : 6) {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.semibold))
                    .frame(width: 22, height: 22)
                if !fabState.isCollapsed {
                    Text("发布动态")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                }
            }
            .padding(.horizontal, fabState.isCollapsed ? 11 : 16)
            .frame(minWidth: 44, minHeight: 44, maxHeight: 44)
            .background(Color.black.opacity(0.001), in: Capsule())
            .clipShape(Capsule())
            .contentShape(Capsule())
            .legacyGlass(.regular.interactive(), in: .capsule)
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .zIndex(50)
        .animation(.snappy(duration: 0.24), value: fabState.isCollapsed)
    }
}
