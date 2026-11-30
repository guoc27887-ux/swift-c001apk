import CoolapkKit
import PhotosUI
import SwiftUI
import UIKit

@MainActor
@Observable
public final class ChatThreadViewModel {
    public let ukey: String
    public let peerUID: String

    public private(set) var messages: [ChatMessage] = []
    public private(set) var resolvedImages: [String: URL] = [:]
    public private(set) var failedImageIDs: Set<String> = []
    public private(set) var localPreviewImages: [String: Data] = [:]
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var hasMore = false

    private var currentPage = 1
    private var resolvingIDs: Set<String> = []

    public init(ukey: String, peerUID: String) {
        self.ukey = ukey
        self.peerUID = peerUID
    }

    public func isHTTPURLString(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    public func resolvedImageURL(for message: ChatMessage) -> String {
        if isHTTPURLString(message.messagePic) {
            return message.messagePic
        }
        if let resolved = resolvedImages[message.id]?.absoluteString,
           isHTTPURLString(resolved) {
            return resolved
        }
        return ""
    }

    public func needsRemoteImageResolution(for message: ChatMessage) -> Bool {
        guard !message.id.hasPrefix("local-"),
              resolvedImageURL(for: message).isEmpty else {
            return false
        }
        return !message.messagePic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || message.message.contains("[图片]")
    }

    public func loadInitial(appState: AppState) async {
        currentPage = 1
        hasMore = false
        isLoading = true
        defer { isLoading = false }
        await fetch(page: 1, append: false, appState: appState)
    }

    public func loadOlder(appState: AppState) async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        await fetch(page: currentPage + 1, append: true, appState: appState)
    }

    private func fetch(page: Int, append: Bool, appState: AppState) async {
        do {
            let fetched = try await API.chatMessages(ukey: ukey, peerUID: peerUID, page: page)
            let filtered = fetched.filter { !$0.isLongTimeFlag && $0.hasVisibleMessageContent }
            if append {
                var seen = Set(messages.map(\.id))
                let unique = filtered.filter { seen.insert($0.id).inserted }
                messages = Self.sortedChronological(unique + messages)
                hasMore = !unique.isEmpty && filtered.count >= 15
            } else {
                let localPending = messages.filter { $0.id.hasPrefix("local-") }
                let existingIDs = Set(filtered.map(\.id))
                let trailingLocal = localPending.filter { !existingIDs.contains($0.id) }
                messages = Self.sortedChronological(filtered + trailingLocal)
                hasMore = filtered.count >= 15
            }
            currentPage = page
        } catch {
            if !append {
                hasMore = false
            }
            _ = await appState.handleAPIError(error)
        }
    }

    private static func sortedChronological(_ items: [ChatMessage]) -> [ChatMessage] {
        var remote: [ChatMessage] = []
        var local: [ChatMessage] = []
        for item in items {
            if item.id.hasPrefix("local-") {
                local.append(item)
            } else {
                remote.append(item)
            }
        }
        remote.sort { lhs, rhs in
            let lTime = lhs.dateline?.timeIntervalSince1970 ?? 0
            let rTime = rhs.dateline?.timeIntervalSince1970 ?? 0
            if lTime != rTime {
                return lTime < rTime
            }
            if let lNum = Int64(lhs.id), let rNum = Int64(rhs.id), lNum != rNum {
                return lNum < rNum
            }
            return lhs.id < rhs.id
        }
        return remote + local
    }

    public func resolveImageIfNeeded(for message: ChatMessage, force: Bool = false) async {
        guard needsRemoteImageResolution(for: message),
              force || !failedImageIDs.contains(message.id),
              resolvingIDs.insert(message.id).inserted else { return }
        defer { resolvingIDs.remove(message.id) }
        failedImageIDs.remove(message.id)
        if let resolved = try? await CoolapkClient.shared.resolveMessageImageURL(id: message.id) {
            resolvedImages[message.id] = resolved
        } else {
            failedImageIDs.insert(message.id)
        }
    }

    public func sendText(_ text: String, appState: AppState) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let localID = "local-\(UUID().uuidString)"
        let myUID = appState.accounts.activeUID ?? ""
        let myAvatar = appState.currentUserProfile?.avatar ?? appState.accounts.activeAccount?.avatar ?? ""

        let local = ChatMessage(
            id: localID,
            fromUID: myUID,
            fromAvatar: myAvatar,
            message: trimmed,
            deliveryState: .sending
        )
        withAnimation(.snappy(duration: 0.22)) {
            messages.append(local)
        }

        do {
            let sent = try await API.sendChatMessage(uid: peerUID, text: trimmed)
            replaceLocal(localID: localID, with: sent.first)
        } catch {
            markFailed(localID: localID, error: error.localizedDescription)
            _ = await appState.handleAPIError(error)
        }
    }

    public func sendImageData(_ data: Data, filename: String, mimeType: String, resolution: String, appState: AppState) async {
        let localID = "local-\(UUID().uuidString)"
        let myUID = appState.accounts.activeUID ?? ""
        let myAvatar = appState.currentUserProfile?.avatar ?? appState.accounts.activeAccount?.avatar ?? ""

        let local = ChatMessage(
            id: localID,
            fromUID: myUID,
            fromAvatar: myAvatar,
            message: "[图片]",
            deliveryState: .sending
        )
        localPreviewImages[localID] = data
        withAnimation(.snappy(duration: 0.22)) {
            messages.append(local)
        }

        do {
            let ossPath = try await CoolapkClient.shared.uploadChatImageToOSS(
                data: data,
                filename: filename,
                mimeType: mimeType,
                resolution: resolution,
                toUID: peerUID
            )
            let sent = try await API.sendChatMessage(uid: peerUID, text: "", picturePath: ossPath)
            replaceLocal(localID: localID, with: sent.first)
        } catch {
            markFailed(localID: localID, error: error.localizedDescription)
            _ = await appState.handleAPIError(error)
        }
    }

    public func deleteMessage(_ message: ChatMessage, appState: AppState) async {
        if message.id.hasPrefix("local-") {
            localPreviewImages.removeValue(forKey: message.id)
            withAnimation(.snappy(duration: 0.2)) {
                messages.removeAll { $0.id == message.id }
            }
            return
        }
        do {
            try await API.deleteChatMessage(ukey: ukey, id: message.id)
            localPreviewImages.removeValue(forKey: message.id)
            resolvedImages.removeValue(forKey: message.id)
            failedImageIDs.remove(message.id)
            withAnimation(.snappy(duration: 0.2)) {
                messages.removeAll { $0.id == message.id }
            }
            appState.showToast("已删除消息")
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func replaceLocal(localID: String, with remote: ChatMessage?) {
        let previewData = localPreviewImages.removeValue(forKey: localID)
        guard let idx = messages.firstIndex(where: { $0.id == localID }) else { return }
        if let remote {
            if let previewData {
                localPreviewImages[remote.id] = previewData
            }
            messages[idx] = remote
            if needsRemoteImageResolution(for: remote) {
                Task { await resolveImageIfNeeded(for: remote) }
            }
        } else {
            if let previewData {
                localPreviewImages[localID] = previewData
            }
            messages[idx].deliveryState = .sent
        }
    }

    private func markFailed(localID: String, error: String) {
        guard let idx = messages.firstIndex(where: { $0.id == localID }) else { return }
        messages[idx].deliveryState = .failed(error)
    }
}

public struct ChatThreadView: View {
    public let ukey: String
    public let peerUID: String
    public let peerName: String
    public let peerAvatar: String

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.colorScheme) private var colorScheme
    @State private var chatSeed = UUID().uuidString
    @State private var viewModel: ChatThreadViewModel
    @State private var draftText = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var lastObservedTailID: String?
    @State private var isNearBottom = true
    @State private var isLoadingOlderKeepAnchor = false
    @State private var loadedImageSizes: [String: CGSize] = [:]
    @State private var showEmojiPanel = false
    @State private var isEmojiMounted = false
    @State private var isKeyboardVisible = false
    @State private var emojiUnmountTask: Task<Void, Never>?
    @State private var scrollSettleTask: Task<Void, Never>?
    @FocusState private var isComposerFocused: Bool

    private let bottomAnchorID = "chat-bottom-anchor"

    public init(ukey: String, peerUID: String, peerName: String, peerAvatar: String) {
        self.ukey = ukey
        self.peerUID = peerUID
        self.peerName = peerName
        self.peerAvatar = coolapkNormalizedURL(peerAvatar)
        self._viewModel = State(initialValue: ChatThreadViewModel(ukey: ukey, peerUID: peerUID))
    }

    private var visibleMessages: [ChatMessage] {
        viewModel.messages.filter { !$0.isLongTimeFlag && $0.hasVisibleMessageContent }
    }

    private var resolvedPeerAvatar: String {
        if !peerAvatar.isEmpty { return peerAvatar }
        if let fromMsg = viewModel.messages.first(where: { $0.fromUID == peerUID && !$0.fromAvatar.isEmpty })?.fromAvatar {
            return fromMsg
        }
        return appState.cachedUserProfile(uid: peerUID)?.avatar ?? ""
    }

    public var body: some View {
        let items = visibleMessages

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !items.isEmpty && viewModel.hasMore {
                        Button {
                            let anchorID = items.first?.id
                            isLoadingOlderKeepAnchor = true
                            Task {
                                await viewModel.loadOlder(appState: appState)
                                if let anchorID {
                                    await Task.yield()
                                    var tx = Transaction(animation: nil)
                                    tx.disablesAnimations = true
                                    withTransaction(tx) {
                                        proxy.scrollTo(anchorID, anchor: .top)
                                    }
                                }
                                isLoadingOlderKeepAnchor = false
                            }
                        } label: {
                            if viewModel.isLoadingMore {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("加载更早消息")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .disabled(viewModel.isLoadingMore)
                    }

                    ForEach(Array(items.enumerated()), id: \.element.id) { index, msg in
                        let prev = index > 0 ? items[index - 1] : nil
                        let next = index + 1 < items.count ? items[index + 1] : nil
                        let showsTimeAbove = shouldShowTimestampHeader(current: msg, previous: prev)
                        let nextShowsTimeAbove = next.map { shouldShowTimestampHeader(current: $0, previous: msg) } ?? false
                        let isFirstInCluster = showsTimeAbove || prev?.fromUID != msg.fromUID
                        let isLastInCluster = nextShowsTimeAbove || next?.fromUID != msg.fromUID

                        VStack(spacing: 6) {
                            if showsTimeAbove {
                                timestampHeader(for: msg)
                            }
                            messageRow(msg, isLastInCluster: isLastInCluster)
                        }
                        .padding(.top, index == 0 ? 4 : (showsTimeAbove ? 14 : (isFirstInCluster ? 10 : 4)))
                        .id(msg.id)
                    }

                    Color.clear
                        .frame(height: 8)
                        .id(bottomAnchorID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geo in
                let maxOffsetY = max(-geo.contentInsets.top, geo.contentSize.height + geo.contentInsets.bottom - geo.containerSize.height)
                return (maxOffsetY - geo.contentOffset.y) <= 120
            } action: { _, nearBottom in
                isNearBottom = nearBottom
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isComposerFocused || showEmojiPanel || isKeyboardVisible {
                    dismissKeyboardAndEmoji()
                }
            }
            .onChange(of: items.last?.id) { _, lastID in
                guard let lastID, !isLoadingOlderKeepAnchor else { return }
                let isInitialArrival = (lastObservedTailID == nil)
                guard lastID != lastObservedTailID else { return }
                lastObservedTailID = lastID
                if isInitialArrival {
                    scheduleInitialBottomAlignment(proxy: proxy)
                } else {
                    let activeUID = appState.accounts.activeUID ?? ""
                    let isTailMine = items.last.map { !$0.fromUID.isEmpty && $0.fromUID == activeUID } ?? false
                    if isTailMine || isNearBottom {
                        withAnimation(.snappy(duration: 0.24)) {
                            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                        }
                    }
                }
            }
            .onChange(of: isComposerFocused) { _, focused in
                if focused {
                    if showEmojiPanel {
                        collapseEmojiPanel(duration: 0.24)
                    }
                    if isNearBottom {
                        scheduleAnimatedBottomScroll(proxy: proxy)
                    }
                }
            }
            .onChange(of: showEmojiPanel) { _, visible in
                if visible && isNearBottom {
                    scheduleAnimatedBottomScroll(proxy: proxy)
                }
            }
            .onChange(of: isKeyboardVisible) { _, visible in
                if visible && isNearBottom {
                    scheduleAnimatedBottomScroll(proxy: proxy)
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                composerBar
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .onDisappear {
            emojiUnmountTask?.cancel()
            emojiUnmountTask = nil
            scrollSettleTask?.cancel()
            scrollSettleTask = nil
        }
        .c001PageBackground()
        .navigationTitle(peerName.isEmpty ? "私信" : peerName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    appState.push(.user(
                        uid: peerUID,
                        initialUsername: peerName,
                        initialAvatar: resolvedPeerAvatar,
                        transitionID: nil
                    ))
                } label: {
                    AvatarView(url: resolvedPeerAvatar, size: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看用户主页")
            }
        }
        .task {
            appState.markThreadReadByUkey(ukey: ukey, uid: peerUID)
            await viewModel.loadInitial(appState: appState)
        }
        .environment(\.openURL, OpenURLAction { url in
            appState.openRawLink(url.absoluteString)
            return .handled
        })
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let encoded = await Task.detached(priority: .userInitiated, operation: { () -> (Data, String)? in
                       guard let image = UIImage(data: data),
                             let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
                       let res = "\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
                       return (jpeg, res)
                   }).value {
                    await viewModel.sendImageData(
                        encoded.0,
                        filename: "\(UUID().uuidString).jpg",
                        mimeType: "image/jpeg",
                        resolution: encoded.1,
                        appState: appState
                    )
                }
                selectedPhotoItem = nil
            }
        }
    }

    private func shouldShowTimestampHeader(current: ChatMessage, previous: ChatMessage?) -> Bool {
        if current.isLongTimeFlag { return true }
        guard let previous else { return current.dateline != nil }
        guard let curDate = current.dateline, let prevDate = previous.dateline else { return false }
        return abs(curDate.timeIntervalSince(prevDate)) >= 300
    }

    @ViewBuilder
    private func timestampHeader(for msg: ChatMessage) -> some View {
        let label = Formatting.chatTimestamp(msg.dateline)
        if !label.isEmpty {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 3)
        }
    }

    @ViewBuilder
    private func messageRow(_ msg: ChatMessage, isLastInCluster: Bool) -> some View {
        let activeUID = appState.accounts.activeUID ?? ""
        let isMine = !activeUID.isEmpty && msg.fromUID == activeUID
        let myAvatar = !msg.fromAvatar.isEmpty
            ? msg.fromAvatar
            : (appState.currentUserProfile?.avatar ?? appState.accounts.activeAccount?.avatar ?? "")
        let myName = appState.currentUserProfile?.username ?? appState.accounts.activeAccount?.displayName ?? ""
        let effectivePeerAvatar = !msg.fromAvatar.isEmpty ? msg.fromAvatar : resolvedPeerAvatar
        let picURL = viewModel.resolvedImageURL(for: msg)
        let showsImageSlot = !picURL.isEmpty || viewModel.localPreviewImages[msg.id] != nil || viewModel.needsRemoteImageResolution(for: msg)
        let hasText = !msg.message.isEmpty && msg.message != "[图片]"
        let bubbleShape = IMessageBubbleShape(isMine: isMine, showTail: isLastInCluster)
        let incomingFill: Color = colorScheme == .dark
            ? Color(.tertiarySystemGroupedBackground)
            : Color(uiColor: .systemGray5)
        let avatarSize: CGFloat = 40
        let rowAvatarID = "chat-row-avatar-\(chatSeed)-\(msg.id)"

        HStack(alignment: .bottom, spacing: 10) {
            if isMine {
                Spacer(minLength: 44)
            } else if isLastInCluster {
                Button {
                    appState.push(.user(
                        uid: peerUID,
                        initialUsername: peerName,
                        initialAvatar: effectivePeerAvatar,
                        transitionID: rowAvatarID
                    ))
                } label: {
                    AvatarView(url: effectivePeerAvatar, size: avatarSize)
                        .applyZoomSource(id: rowAvatarID, in: zoomNamespace, cornerRadius: avatarSize * 0.5)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: avatarSize, height: 1)
            }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 5) {
                if showsImageSlot {
                    chatImageBubble(for: msg, resolvedURL: picURL)
                }

                if hasText {
                    EmojiBundleStore.richEmojiText(
                        msg.message,
                        emojiPointSize: 22 * appState.settings.fontScale,
                        showEmoji: appState.settings.showEmoji
                    )
                    .font(.system(size: 16.5 * appState.settings.fontScale))
                    .lineSpacing(2.5)
                    .foregroundStyle(isMine ? Color.white : Color.primary)
                    .tint(isMine ? Color.white : Color.accentColor)
                    .padding(.vertical, 11)
                    .padding(.leading, isMine ? 16 : 20)
                    .padding(.trailing, isMine ? 20 : 16)
                    .background {
                        if isMine {
                            bubbleShape.fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.06, green: 0.53, blue: 1.0),
                                        Color(red: 0.0, green: 0.45, blue: 0.98)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        } else {
                            bubbleShape
                                .fill(incomingFill)
                                .overlay {
                                    bubbleShape.stroke(
                                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.04),
                                        lineWidth: 0.5
                                    )
                                }
                        }
                    }
                    .contentShape(.contextMenuPreview, bubbleShape)
                }

                if case .sending = msg.deliveryState {
                    Text("正在发送…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                } else if case let .failed(reason) = msg.deliveryState {
                    Text("发送失败：\(reason)")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }
            }
            .contextMenu {
                if !msg.message.isEmpty {
                    Button {
                        UIPasteboard.general.string = FeedHTMLParser.plainText(msg.message)
                        appState.showToast("已复制")
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
                Button(role: .destructive) {
                    Task { await viewModel.deleteMessage(msg, appState: appState) }
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }

            if isMine {
                if isLastInCluster {
                    Button {
                        if !activeUID.isEmpty {
                            appState.push(.user(
                                uid: activeUID,
                                initialUsername: myName,
                                initialAvatar: myAvatar,
                                transitionID: rowAvatarID
                            ))
                        }
                    } label: {
                        AvatarView(url: myAvatar, size: avatarSize)
                            .applyZoomSource(id: rowAvatarID, in: zoomNamespace, cornerRadius: avatarSize * 0.5)
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear
                        .frame(width: avatarSize, height: 1)
                }
            } else {
                Spacer(minLength: 44)
            }
        }
    }

    @ViewBuilder
    private func chatImageBubble(for msg: ChatMessage, resolvedURL: String) -> some View {
        let localUIImage = viewModel.localPreviewImages[msg.id].flatMap { UIImage(data: $0) }
        let size = chatImageDisplaySize(for: msg, fallbackImageSize: localUIImage?.size)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let chatPicPrefix = "chat-pic-\(chatSeed)-\(msg.id)"
        let hasCachedRemote = !resolvedURL.isEmpty && ImagePipeline.cachedAnyImageSync(urlString: resolvedURL) != nil

        Group {
            if let uiImage = localUIImage, !hasCachedRemote {
                Group {
                    if !resolvedURL.isEmpty {
                        Button {
                            appState.openMedia([FeedMedia(sourceUrl: resolvedURL)], at: 0, sourcePrefix: chatPicPrefix)
                        } label: {
                            Image(uiImage: uiImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: size.width, height: size.height)
                                .clipped()
                                .clipShape(shape)
                                .applyZoomSource(id: "\(chatPicPrefix)-0", in: zoomNamespace, cornerRadius: 18)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .clipShape(shape)
                    }
                }
                .overlay {
                    if !resolvedURL.isEmpty {
                        RemoteImageView(url: resolvedURL, maxPixelSize: 720, contentMode: .fill) { loadedSize in
                            recordLoadedImageSize(loadedSize, for: msg.id)
                        }
                        .opacity(0.01)
                        .allowsHitTesting(false)
                    }
                }
            } else if !resolvedURL.isEmpty {
                Button {
                    appState.openMedia([FeedMedia(sourceUrl: resolvedURL)], at: 0, sourcePrefix: chatPicPrefix)
                } label: {
                    RemoteImageView(url: resolvedURL, maxPixelSize: 720, contentMode: .fill) { loadedSize in
                        recordLoadedImageSize(loadedSize, for: msg.id)
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .clipShape(shape)
                    .contentShape(shape)
                    .applyZoomSource(id: "\(chatPicPrefix)-0", in: zoomNamespace, cornerRadius: 18)
                }
                .buttonStyle(.plain)
            } else if viewModel.failedImageIDs.contains(msg.id) {
                Button {
                    Task { await viewModel.resolveImageIfNeeded(for: msg, force: true) }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.title3)
                        Text("点击重试加载图片")
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .frame(width: size.width, height: size.height)
                    .background(Color(.secondarySystemFill), in: shape)
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .frame(width: size.width, height: size.height)
                    .background(Color(.secondarySystemFill), in: shape)
                    .task(id: msg.id) {
                        await viewModel.resolveImageIfNeeded(for: msg)
                    }
            }
        }
        .overlay {
            shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 0.5)
        }
    }

    private func recordLoadedImageSize(_ size: CGSize, for msgID: String) {
        guard size.width > 0, size.height > 0 else { return }
        if loadedImageSizes[msgID] != size {
            loadedImageSizes[msgID] = size
        }
    }

    private func chatImageDisplaySize(for msg: ChatMessage, fallbackImageSize: CGSize? = nil) -> CGSize {
        let ratio: CGFloat = {
            if let loaded = loadedImageSizes[msg.id], loaded.width > 0, loaded.height > 0 {
                return loaded.width / loaded.height
            }
            if let fallbackImageSize, fallbackImageSize.width > 0, fallbackImageSize.height > 0 {
                return fallbackImageSize.width / fallbackImageSize.height
            }
            if let inferred = Self.inferredChatImageRatio(from: msg.messagePic) {
                return inferred
            }
            return 1.0
        }()
        let clampedRatio = max(0.45, min(ratio, 2.1))
        let maxW: CGFloat = 232
        let maxH: CGFloat = 270
        var width: CGFloat = clampedRatio >= 1.0 ? maxW : max(124, maxH * clampedRatio)
        var height = width / clampedRatio
        if height > maxH {
            height = maxH
            width = max(120, height * clampedRatio)
        }
        if width > maxW {
            width = maxW
            height = max(110, width / clampedRatio)
        }
        return CGSize(width: round(width), height: round(height))
    }

    private static func inferredChatImageRatio(from rawURL: String) -> CGFloat? {
        guard !rawURL.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"[._@](\d{2,5})x(\d{2,5})(?:\D|$)"#),
              let match = regex.firstMatch(in: rawURL, range: NSRange(rawURL.startIndex..<rawURL.endIndex, in: rawURL)),
              let wRange = Range(match.range(at: 1), in: rawURL),
              let hRange = Range(match.range(at: 2), in: rawURL),
              let width = Double(rawURL[wRange]),
              let height = Double(rawURL[hRange]),
              width > 0,
              height > 0 else {
            return nil
        }
        return CGFloat(width / height)
    }

    private func scheduleInitialBottomAlignment(proxy: ScrollViewProxy) {
        scrollSettleTask?.cancel()
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
        }
        scrollSettleTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            var yieldTx = Transaction(animation: nil)
            yieldTx.disablesAnimations = true
            withTransaction(yieldTx) {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, isNearBottom else { return }
            var settleTx = Transaction(animation: nil)
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private func scheduleAnimatedBottomScroll(proxy: ScrollViewProxy) {
        scrollSettleTask?.cancel()
        scrollSettleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, isNearBottom else { return }
            withAnimation(.snappy(duration: 0.24)) {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private func collapseEmojiPanel(duration: Double) {
        emojiUnmountTask?.cancel()
        withAnimation(.easeOut(duration: duration)) {
            showEmojiPanel = false
        }
        emojiUnmountTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 30))
            guard !Task.isCancelled, !showEmojiPanel else { return }
            isEmojiMounted = false
        }
    }

    private func dismissKeyboardAndEmoji() {
        isComposerFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if showEmojiPanel || isEmojiMounted {
            collapseEmojiPanel(duration: 0.22)
        }
    }

    private func toggleEmojiAndKeyboard() {
        if showEmojiPanel {
            collapseEmojiPanel(duration: 0.24)
            isComposerFocused = true
        } else {
            emojiUnmountTask?.cancel()
            emojiUnmountTask = nil
            isComposerFocused = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            isEmojiMounted = true
            withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                showEmojiPanel = true
            }
        }
    }

    private var composerBar: some View {
        let canSend = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let pickerHeight: CGFloat = isKeyboardVisible ? 204 : 260
        let slotHeight: CGFloat = showEmojiPanel ? (pickerHeight + 6) : 0

        return VStack(spacing: 0) {
            LegacyGlassContainer(spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Image(systemName: "photo")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .legacyGlass(.regular.interactive(), in: .circle)
                            .foregroundStyle(.primary)
                    }

                    Button {
                        toggleEmojiAndKeyboard()
                    } label: {
                        Image(systemName: showEmojiPanel ? "keyboard" : "face.smiling")
                            .font(.body.weight(.semibold))
                            .contentTransition(.identity)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .legacyGlass(.regular.interactive(), in: .circle)
                            .foregroundStyle(showEmojiPanel ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showEmojiPanel ? "切换键盘" : "选择表情")

                    TextField("发私信…", text: $draftText, axis: .vertical)
                        .font(.body)
                        .lineLimit(1...5)
                        .focused($isComposerFocused)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .legacyGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    Button {
                        let text = draftText
                        draftText = ""
                        Task { await viewModel.sendText(text, appState: appState) }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.body.weight(.bold))
                            .frame(width: 44, height: 44)
                            .background(
                                canSend ? Color(red: 0.0, green: 0.478, blue: 1.0) : Color.clear,
                                in: Circle()
                            )
                            .legacyGlass(.regular.interactive(), in: .circle)
                            .foregroundStyle(canSend ? Color.white : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
            }
            .padding(.bottom, 8)

            if isEmojiMounted || showEmojiPanel {
                ZStack(alignment: .top) {
                    EmojiPickerView(height: pickerHeight) { name in
                        draftText += name
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 0.5)
                    }
                    .padding(.bottom, 6)
                    .opacity(showEmojiPanel ? 1 : 0)
                }
                .frame(height: slotHeight, alignment: .top)
                .clipped()
                .allowsHitTesting(showEmojiPanel)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }
}

private struct IMessageBubbleShape: Shape {
    let isMine: Bool
    let showTail: Bool

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let tailWidth: CGFloat = 5
        guard width > tailWidth + 12, height > 16 else {
            return RoundedRectangle(cornerRadius: 20, style: .continuous).path(in: rect)
        }

        if !showTail {
            let insetRect = CGRect(
                x: isMine ? 0 : tailWidth,
                y: 0,
                width: width - tailWidth,
                height: height
            )
            return RoundedRectangle(cornerRadius: 20, style: .continuous).path(in: insetRect)
        }

        let bodyRight = width - tailWidth
        let radius = min(20, min(bodyRight, height) * 0.46)

        var path = Path()
        path.move(to: CGPoint(x: radius, y: 0))
        path.addLine(to: CGPoint(x: bodyRight - radius, y: 0))
        path.addQuadCurve(
            to: CGPoint(x: bodyRight, y: radius),
            control: CGPoint(x: bodyRight, y: 0)
        )
        path.addLine(to: CGPoint(x: bodyRight, y: max(radius, height - 13)))
        path.addCurve(
            to: CGPoint(x: width, y: height),
            control1: CGPoint(x: bodyRight, y: height - 5),
            control2: CGPoint(x: width - 1.5, y: height - 1)
        )
        path.addCurve(
            to: CGPoint(x: bodyRight - 6, y: height - 2.5),
            control1: CGPoint(x: width - 3, y: height),
            control2: CGPoint(x: bodyRight - 2, y: height - 0.5)
        )
        path.addQuadCurve(
            to: CGPoint(x: bodyRight - min(18, bodyRight * 0.4), y: height),
            control: CGPoint(x: bodyRight - 10, y: height)
        )
        path.addLine(to: CGPoint(x: radius, y: height))
        path.addQuadCurve(
            to: CGPoint(x: 0, y: height - radius),
            control: CGPoint(x: 0, y: height)
        )
        path.addLine(to: CGPoint(x: 0, y: radius))
        path.addQuadCurve(
            to: CGPoint(x: radius, y: 0),
            control: CGPoint(x: 0, y: 0)
        )
        path.closeSubpath()

        if isMine {
            return path
        }
        let mirrored = CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -width, y: 0)
        return path.applying(mirrored)
    }
}
