import SwiftUI
import UIKit

// MARK: - LegacyGlass: iOS 18 backport of the iOS 26 Liquid Glass chrome
//
// This file is part of the iOS 18 backport of Swift C001APK (S001).
// Original project © AsrielXuwu, licensed under AGPL-3.0; this backport
// keeps the same license and attribution.
//
// The first backport build mimicked Telegram's LegacyGlassView
// (CABackdropLayer + private CAFilter blur + CAMeshTransform warp). On a
// real iOS 18 device that stack rendered too transparent: the private
// backdrop path did not take effect reliably, leaving little more than a
// tint wash, so text behind the glass stayed legible.
//
// This build replaces the foundation with the four-layer recipe that
// huami's XHSNative tweak uses to fake Liquid Glass below iOS 26 — all
// public API, assembled in `LegacyGlassBackdropUIView`:
//
//   1. Real blur base: a `UIVisualEffectView` with
//      `UIBlurEffect(style: .systemUltraThinMaterial)`. Its intensity is
//      dialled with a paused `UIViewPropertyAnimator`: the animator's
//      animation installs the blur effect and `fractionComplete` is left
//      scrubbed at a fixed progress, so the blur stays parked at that
//      concentration (XHSNative exposes this as its "blur strength"
//      setting; here it is a fixed, deliberately thick value). If the
//      animator trick ever fails to install an effect, the code falls
//      back to the full-strength effect — the glass can never end up
//      with no blur at all.
//   2. Translucent fill: a plain view with a dynamic (light/dark) solid
//      colour over the blur, controlling body and tone of the glass.
//      The style's `tint` is composited as one more translucent layer
//      above the fill, with the tint colour's own alpha.
//   3. Pre-rendered highlight textures: the bright refractive rim and
//      the soft inner shadow are NOT computed live. Two images are drawn
//      once with CoreGraphics, cached, and stretched over the control
//      with `resizableImage(withCapInsets:)` nine-patching — the eye
//      reads the painted edge as refraction. This replaces the old
//      CAMeshTransform warp entirely; no private API remains.
//   4. Edge fade: where a bar's glass meets scrolling content, the
//      `scrollEdgeEffectStyle` shim below paints a gradient from the
//      page background colour to transparent at the scroll edge, so
//      content visually melts into the background under the bar.
//
// Known approximations versus real iOS 26 glass:
//   * `LegacyGlassContainer` does not blend the shapes of neighbouring
//     glass elements the way `GlassEffectContainer` does; children render
//     independently. For the non-overlapping capsules/circles used across
//     this app the difference is not visible.
//   * The `.interactive()` flag is accepted for API compatibility but has
//     no press-state animation (iOS 26 scales/brightens interactive glass
//     while pressed; a background modifier cannot observe the enclosing
//     button's pressed state).
//   * The edge fade is a colour gradient, not iOS 26's live blur fade;
//     it assumes the page background is `systemGroupedBackground`, which
//     is what the app's pages use (in dark mode that colour is black,
//     matching the app's OLED pure-black pages too).

// MARK: - Style value (mirrors the used subset of SwiftUI.Glass)

public struct LegacyGlassStyle {
    public var tint: Color?
    public var isInteractive: Bool

    public init(tint: Color? = nil, isInteractive: Bool = false) {
        self.tint = tint
        self.isInteractive = isInteractive
    }

    public static var regular: LegacyGlassStyle { LegacyGlassStyle() }

    /// API-compatible placeholder: on iOS 18 `.clear` glass is rendered with
    /// the same backdrop treatment as `.regular` (the app never uses it).
    public static var clear: LegacyGlassStyle { LegacyGlassStyle() }

    public func tint(_ color: Color) -> LegacyGlassStyle {
        var copy = self
        copy.tint = color
        return copy
    }

    public func interactive(_ isEnabled: Bool = true) -> LegacyGlassStyle {
        var copy = self
        copy.isInteractive = isEnabled
        return copy
    }
}

// MARK: - Pre-rendered rim / shadow textures (layer 3)

/// The rim and inner-shadow images are drawn once, cached, and stretched
/// over each control with nine-patch cap insets. The drawn corner radius
/// equals the cap inset, so capsule/circle/rounded-rect clips all pick up
/// a continuous bright rim and a soft dark inner edge.
@MainActor
private enum LegacyGlassTextureCache {
    /// Side length of the source textures; cap insets are half minus one,
    /// leaving a 2×2 stretchable centre.
    static let textureSide: CGFloat = 48
    static var capInset: CGFloat { textureSide / 2 - 1 }

    static let rimLight: UIImage = makeRimImage(dark: false)
    static let rimDark: UIImage = makeRimImage(dark: true)
    static let shadowLight: UIImage = makeShadowImage(dark: false)
    static let shadowDark: UIImage = makeShadowImage(dark: true)

    static func rim(dark: Bool) -> UIImage { dark ? rimDark : rimLight }
    static func shadow(dark: Bool) -> UIImage { dark ? shadowDark : shadowLight }

    private static func makeRimImage(dark: Bool) -> UIImage {
        let size = CGSize(width: textureSide, height: textureSide)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cg = context.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let radius = capInset
            let clipPath = UIBezierPath(roundedRect: rect, cornerRadius: radius)

            // Top sheen wash: bright at the top edge, gone by mid-height.
            // The gradient lives inside the top cap region, so the
            // nine-patch stretch never smears it.
            cg.saveGState()
            clipPath.addClip()
            let wash = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor.white.withAlphaComponent(dark ? 0.10 : 0.18).cgColor,
                    UIColor.white.withAlphaComponent(0).cgColor
                ] as CFArray,
                locations: [0, 0.55]
            )!
            cg.drawLinearGradient(
                wash,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: size.height),
                options: []
            )
            cg.restoreGState()

            // Rim stroke: clip to the stroked outline of the rounded rect
            // and fill it with a vertical gradient — strong at the top,
            // softer at the bottom, like light catching a lens edge.
            let strokePath = UIBezierPath(
                roundedRect: rect.insetBy(dx: 1, dy: 1),
                cornerRadius: radius - 1
            )
            cg.saveGState()
            let strokedOutline = strokePath.cgPath.copy(
                strokingWithWidth: 2,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 10
            )
            cg.addPath(strokedOutline)
            cg.clip()
            let rim = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor.white.withAlphaComponent(dark ? 0.55 : 0.95).cgColor,
                    UIColor.white.withAlphaComponent(dark ? 0.22 : 0.45).cgColor,
                    UIColor.white.withAlphaComponent(dark ? 0.12 : 0.28).cgColor
                ] as CFArray,
                locations: [0, 0.5, 1]
            )!
            cg.drawLinearGradient(
                rim,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: size.height),
                options: []
            )
            cg.restoreGState()
        }
        return image.resizableImage(
            withCapInsets: UIEdgeInsets(
                top: capInset, left: capInset, bottom: capInset, right: capInset
            ),
            resizingMode: .stretch
        )
    }

    private static func makeShadowImage(dark: Bool) -> UIImage {
        let size = CGSize(width: textureSide, height: textureSide)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cg = context.cgContext
            let rect = CGRect(origin: .zero, size: size)
            let clipPath = UIBezierPath(roundedRect: rect, cornerRadius: capInset)
            cg.saveGState()
            clipPath.addClip()

            // Inset shadow as four edge gradients. Each gradient is
            // shorter than the cap inset on its side, so stretching the
            // centre never distorts the falloff.
            func edgeGradient(alpha: CGFloat) -> CGGradient {
                CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        UIColor.black.withAlphaComponent(alpha).cgColor,
                        UIColor.black.withAlphaComponent(0).cgColor
                    ] as CFArray,
                    locations: [0, 1]
                )!
            }
            // Top edge (falls downward).
            cg.drawLinearGradient(
                edgeGradient(alpha: dark ? 0.30 : 0.14),
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: 10),
                options: []
            )
            // Bottom edge (rises upward, slightly stronger — the glass
            // appears to sit on the content below it).
            cg.drawLinearGradient(
                edgeGradient(alpha: dark ? 0.38 : 0.18),
                start: CGPoint(x: 0, y: size.height),
                end: CGPoint(x: 0, y: size.height - 12),
                options: []
            )
            // Leading / trailing edges (gentler).
            cg.drawLinearGradient(
                edgeGradient(alpha: dark ? 0.22 : 0.10),
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 9, y: 0),
                options: []
            )
            cg.drawLinearGradient(
                edgeGradient(alpha: dark ? 0.22 : 0.10),
                start: CGPoint(x: size.width, y: 0),
                end: CGPoint(x: size.width - 9, y: 0),
                options: []
            )
            cg.restoreGState()
        }
        return image.resizableImage(
            withCapInsets: UIEdgeInsets(
                top: capInset, left: capInset, bottom: capInset, right: capInset
            ),
            resizingMode: .stretch
        )
    }
}

// MARK: - Backdrop host view (four-layer stack)

public final class LegacyGlassBackdropUIView: UIView {
    /// Blur concentration the paused animator is scrubbed to. Deliberately
    /// thick: content behind the glass should read as shapes, not text.
    public static let blurIntensity: CGFloat = 0.7

    // Layer 1: animator-controlled real blur.
    private let blurView = UIVisualEffectView(effect: nil)
    private var blurAnimator: UIViewPropertyAnimator?
    private var blurConfigured = false

    // Layer 2: translucent fill + style tint.
    private let fillView = UIView()
    private let tintView = UIView()

    // Layer 3: pre-rendered textures.
    private let shadowImageView = UIImageView()
    private let rimImageView = UIImageView()

    /// The style tint, composited above the fill with its own alpha
    /// (mirrors `Glass.tint(_:)` semantics).
    public var overlayTintColor: UIColor? {
        didSet { tintView.backgroundColor = overlayTintColor }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configureLayers()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    private func configureLayers() {
        backgroundColor = .clear
        isOpaque = false

        blurView.frame = bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.isUserInteractionEnabled = false
        addSubview(blurView)

        // Dynamic fill: adapts to light/dark without trait bookkeeping.
        fillView.backgroundColor = UIColor { traits in
            switch traits.userInterfaceStyle {
            case .dark:
                return UIColor(white: 0.07, alpha: 0.45)
            default:
                return UIColor(white: 1.0, alpha: 0.48)
            }
        }
        fillView.frame = bounds
        fillView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        fillView.isUserInteractionEnabled = false
        addSubview(fillView)

        tintView.frame = bounds
        tintView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tintView.isUserInteractionEnabled = false
        addSubview(tintView)

        for imageView in [shadowImageView, rimImageView] {
            imageView.frame = bounds
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.isUserInteractionEnabled = false
            addSubview(imageView)
        }
        applyAppearanceTextures()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            applyAppearanceTextures()
            configureBlurIfNeeded()
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle {
            applyAppearanceTextures()
        }
    }

    private func applyAppearanceTextures() {
        let dark = traitCollection.userInterfaceStyle == .dark
        shadowImageView.image = LegacyGlassTextureCache.shadow(dark: dark)
        rimImageView.image = LegacyGlassTextureCache.rim(dark: dark)
    }

    /// Installs the blur effect through a paused animator scrubbed to
    /// `blurIntensity`. Runs once, when the view first lands in a window
    /// (the animator trick needs a live hierarchy to take effect).
    private func configureBlurIfNeeded() {
        guard !blurConfigured else { return }
        blurConfigured = true

        let effect = UIBlurEffect(style: .systemUltraThinMaterial)
        let animator = UIViewPropertyAnimator(duration: 1.0, curve: .linear) { [blurView] in
            blurView.effect = effect
        }
        animator.fractionComplete = Self.blurIntensity
        blurAnimator = animator

        // Safety net: if the paused-animator trick did not install an
        // effect on this system, use the full-strength effect directly.
        // Full ultra-thin blur is thicker than the dialled value, never
        // thinner — the glass cannot regress to "no blur at all".
        if blurView.effect == nil {
            blurView.effect = effect
        }
    }
}

public struct LegacyGlassBackdropView: UIViewRepresentable {
    public var tint: Color?

    public init(tint: Color? = nil) {
        self.tint = tint
    }

    public func makeUIView(context: Context) -> LegacyGlassBackdropUIView {
        let view = LegacyGlassBackdropUIView()
        view.isUserInteractionEnabled = false
        view.overlayTintColor = tint.map { UIColor($0) }
        return view
    }

    public func updateUIView(_ uiView: LegacyGlassBackdropUIView, context: Context) {
        uiView.overlayTintColor = tint.map { UIColor($0) }
    }
}

// MARK: - SwiftUI modifier (drop-in replacement for View.glassEffect)

private struct LegacyGlassModifier<S: Shape>: ViewModifier {
    let style: LegacyGlassStyle
    let shape: S

    func body(content: Content) -> some View {
        content.background {
            // The whole four-layer stack lives in the UIKit backdrop view;
            // the SwiftUI shape only clips it (capsule / circle / rounded
            // rect), exactly as the iOS 26 glass would be clipped.
            LegacyGlassBackdropView(tint: style.tint)
                .clipShape(shape)
        }
    }
}

public extension View {
    /// iOS 18 replacement for `glassEffect(_:in:)`. Keeps the original
    /// layout, corner shape and tint semantics; see the file header for
    /// the implementation strategy and its approximations.
    func legacyGlass<S: Shape>(_ style: LegacyGlassStyle = .regular, in shape: S) -> some View {
        modifier(LegacyGlassModifier(style: style, shape: shape))
    }
}

// MARK: - Container (approximation of GlassEffectContainer)

public struct LegacyGlassContainer<Content: View>: View {
    public let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        // iOS 26 merges the glass shapes of children closer than `spacing`
        // into one continuous lens. On iOS 18 each child renders its own
        // backdrop independently; for the separated capsules and circles
        // used in this app the result is visually equivalent.
        content
    }
}

// MARK: - iOS 26 scroll-edge / safe-area / tab-bar shims
//
// These modifiers only exist in the iOS 26 SDK. The shims below keep the
// original call sites compiling on an iOS 18 deployment target:
//   * scrollEdgeEffectStyle: iOS 26 fades/blur content as it slides under
//     a scroll edge (the app's top bars). The shim paints a gradient from
//     the page background colour to transparent at each requested edge,
//     so content melts into the background under the bar — a colour
//     approximation of the live effect (see the file header).
//   * scrollEdgeEffectHidden: the fade above is opt-in via the style
//     modifier, so views that never asked for a style have no effect to
//     hide; this stays a no-op.
//   * safeAreaBar forwards to safeAreaInset, its iOS 15 predecessor with
//     matching layout semantics for the top/bottom bars used here.
//   * tabBarMinimizeBehavior is implemented for real (see the dedicated
//     section below): the root tab bar slides off the bottom edge on
//     scroll down and returns on scroll up, like the iOS 26 behavior.

public enum LegacyScrollEdgeEffectStyle: Equatable {
    case automatic
    case hard
    case soft
}

public enum LegacyTabBarMinimizeBehavior {
    case automatic
    case onScrollDown
    case onScrollUp
    case never
}

private struct LegacyScrollEdgeFadeModifier: ViewModifier {
    let style: LegacyScrollEdgeEffectStyle?
    let edges: Edge.Set

    func body(content: Content) -> some View {
        content.overlay {
            if let style {
                ZStack {
                    if edges.contains(.top) {
                        edgeFade(edge: .top, style: style)
                    }
                    if edges.contains(.bottom) {
                        edgeFade(edge: .bottom, style: style)
                    }
                    if edges.contains(.leading) {
                        edgeFade(edge: .leading, style: style)
                    }
                    if edges.contains(.trailing) {
                        edgeFade(edge: .trailing, style: style)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func edgeFade(edge: Edge, style: LegacyScrollEdgeEffectStyle) -> some View {
        // `.hard` melts over a shorter distance than `.soft`/`.automatic`.
        let length: CGFloat = style == .hard ? 20 : 36
        let base = Color(.systemGroupedBackground)
        switch edge {
        case .top:
            VStack(spacing: 0) {
                LinearGradient(colors: [base, base.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: length)
                Spacer(minLength: 0)
            }
        case .bottom:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [base.opacity(0), base], startPoint: .top, endPoint: .bottom)
                    .frame(height: length)
            }
        case .leading:
            HStack(spacing: 0) {
                LinearGradient(colors: [base, base.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: length)
                Spacer(minLength: 0)
            }
        case .trailing:
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [base.opacity(0), base], startPoint: .leading, endPoint: .trailing)
                    .frame(width: length)
            }
        }
    }
}

// MARK: - Tab bar minimize behavior (real iOS 18 implementation)
//
// iOS 26's `.tabBarMinimizeBehavior(.onScrollDown)` slides the tab bar
// away while the user scrolls down and brings it back on scroll up. The
// machinery below reproduces that on iOS 18 for this app's root TabView,
// which is a native UITabBarController with a bottom UITabBar:
//
//   * A zero-size anchor view sits behind the TabView; the engine walks
//     its responder chain to find the UITabBarController.
//   * The engine locates the main vertical scroll view of the currently
//     visible page (tab roots here are paging ScrollViews of vertical
//     lists, or Lists) and observes its contentOffset via KVO.
//   * Scrolling down past a 26pt accumulated threshold slides the bar
//     off the bottom edge over 0.25s and shrinks the selected navigation
//     controller's bottom additionalSafeAreaInsets by the bar's own
//     height above the home-indicator area, so list content reclaims
//     the freed strip and can scroll to the screen's bottom edge;
//     scrolling up 10pt, or reaching the top, restores both.
//   * A lightweight timer re-targets the observed scroll view and
//     resets to the shown state when the user switches tabs, pushes or
//     pops, or pages sideways to a different list.
//
// Only a bottom bar is managed: on iPad `.sidebarAdaptable` shows a
// sidebar/top bar instead, which is left alone. When SwiftUI itself
// hides the bar (the chat page), the engine clears its footprint and
// stays out of the way. All engine entry points (timer, KVO, UIKit
// callbacks) run on the main thread by construction.

private struct LegacyTabBarMinimizeModifier: ViewModifier {
    let behavior: LegacyTabBarMinimizeBehavior

    func body(content: Content) -> some View {
        Group {
            if behavior == .never {
                content
            } else {
                content.background(LegacyTabBarMinimizeInstaller(behavior: behavior))
            }
        }
    }
}

private struct LegacyTabBarMinimizeInstaller: UIViewRepresentable {
    let behavior: LegacyTabBarMinimizeBehavior

    func makeUIView(context: Context) -> LegacyTabBarMinimizeAnchorView {
        let view = LegacyTabBarMinimizeAnchorView()
        view.isUserInteractionEnabled = false
        view.behavior = behavior
        return view
    }

    func updateUIView(_ uiView: LegacyTabBarMinimizeAnchorView, context: Context) {
        uiView.behavior = behavior
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: LegacyTabBarMinimizeAnchorView, coordinator: ()) {
        uiView.detachEngine()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: LegacyTabBarMinimizeAnchorView,
        context: Context
    ) -> CGSize? {
        .zero
    }
}

private final class LegacyTabBarMinimizeAnchorView: UIView {
    var behavior: LegacyTabBarMinimizeBehavior = .onScrollDown {
        didSet { engine?.behavior = behavior }
    }
    private var engine: LegacyTabBarMinimizeEngine?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachIfNeeded()
        }
    }

    func attachIfNeeded() {
        guard window != nil else { return }
        if engine == nil {
            engine = LegacyTabBarMinimizeEngine(behavior: behavior)
        }
        engine?.attach(anchor: self)
    }

    func detachEngine() {
        engine?.detach()
        engine = nil
    }
}

private final class LegacyTabBarMinimizeEngine: NSObject {
    var behavior: LegacyTabBarMinimizeBehavior

    private weak var anchorView: UIView?
    private weak var tabBarController: UITabBarController?
    private weak var observedScrollView: UIScrollView?
    private weak var lastSelectedViewController: UIViewController?
    private weak var lastTopViewController: UIViewController?
    private weak var insetAdjustedNavigationController: UINavigationController?

    private var tickTimer: Timer?
    private var isObservingScrollView = false
    private var managesBottomBar = false
    private var barHidden = false
    private var appliedSafeAreaReclaim: CGFloat = 0
    private var lastContentOffsetY: CGFloat = 0
    private var accumulatedDelta: CGFloat = 0

    private static let hideThreshold: CGFloat = 26
    private static let showThreshold: CGFloat = 10
    private static let topGuardDistance: CGFloat = 80
    private static let animationDuration: TimeInterval = 0.25

    init(behavior: LegacyTabBarMinimizeBehavior) {
        self.behavior = behavior
        super.init()
    }

    deinit {
        tickTimer?.invalidate()
        if isObservingScrollView, let observedScrollView {
            observedScrollView.removeObserver(self, forKeyPath: "contentOffset")
        }
    }

    func attach(anchor: UIView) {
        anchorView = anchor
        if tickTimer == nil {
            let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
                self?.tick()
            }
            RunLoop.main.add(timer, forMode: .common)
            tickTimer = timer
        }
        tick()
    }

    func detach() {
        tickTimer?.invalidate()
        tickTimer = nil
        stopObservingScrollView()
        if barHidden {
            setBarHidden(false, animated: false)
        }
        tabBarController?.tabBar.transform = .identity
        tabBarController?.tabBar.isUserInteractionEnabled = true
        tabBarController = nil
        anchorView = nil
    }

    // MARK: Tab bar controller resolution

    private func resolveTabBarController() -> UITabBarController? {
        if let tabBarController {
            return tabBarController
        }
        guard let anchorView else { return nil }
        var responder: UIResponder? = anchorView
        while let current = responder {
            if let controller = current as? UITabBarController {
                tabBarController = controller
                return controller
            }
            responder = current.next
        }
        if let root = anchorView.window?.rootViewController,
           let controller = findTabBarController(in: root) {
            tabBarController = controller
            return controller
        }
        return nil
    }

    private func findTabBarController(in controller: UIViewController) -> UITabBarController? {
        if let controller = controller as? UITabBarController {
            return controller
        }
        for child in controller.children {
            if let found = findTabBarController(in: child) {
                return found
            }
        }
        if let presented = controller.presentedViewController {
            return findTabBarController(in: presented)
        }
        return nil
    }

    // MARK: Periodic re-targeting

    private func tick() {
        guard let controller = resolveTabBarController() else { return }
        let tabBar = controller.tabBar

        if tabBar.isHidden {
            // SwiftUI hid the bar itself (e.g. the chat page): clear any
            // footprint of ours and stay out of the way.
            if barHidden {
                setBarHidden(false, animated: false)
            } else if tabBar.transform != .identity {
                tabBar.transform = .identity
            }
            stopObservingScrollView()
            return
        }

        updateBottomBarEligibility(controller)

        guard managesBottomBar else {
            if barHidden {
                setBarHidden(false, animated: false)
            }
            return
        }

        // Keep the hidden offset in sync with the bar's current height
        // (e.g. after a rotation while hidden).
        if barHidden, tabBar.transform.ty != tabBar.bounds.height {
            tabBar.transform = CGAffineTransform(translationX: 0, y: tabBar.bounds.height)
        }

        let selected = controller.selectedViewController
        let top = (selected as? UINavigationController)?.topViewController
        if selected !== lastSelectedViewController || top !== lastTopViewController {
            lastSelectedViewController = selected
            lastTopViewController = top
            if barHidden {
                setBarHidden(false, animated: false)
            }
            retargetScrollView(in: controller)
            return
        }

        if let best = bestScrollView(in: controller), best !== observedScrollView {
            retargetScrollView(to: best)
        } else if observedScrollView == nil {
            retargetScrollView(in: controller)
        }
    }

    private func updateBottomBarEligibility(_ controller: UITabBarController) {
        // Only meaningful while the bar is shown (transform identity) and
        // laid out at the window's bottom edge; a top bar or sidebar
        // (iPad) never qualifies.
        guard !barHidden, let window = controller.view.window else { return }
        let frame = controller.tabBar.frame
        managesBottomBar = frame.minY > window.bounds.height * 0.5
            && frame.maxY > window.bounds.height - 8
    }

    // MARK: Scroll view discovery

    private func retargetScrollView(in controller: UITabBarController) {
        retargetScrollView(to: bestScrollView(in: controller))
    }

    private func retargetScrollView(to scrollView: UIScrollView?) {
        guard scrollView !== observedScrollView else { return }
        stopObservingScrollView()
        observedScrollView = scrollView
        accumulatedDelta = 0
        if let scrollView {
            lastContentOffsetY = scrollView.contentOffset.y
            scrollView.addObserver(self, forKeyPath: "contentOffset", options: [], context: nil)
            isObservingScrollView = true
        }
    }

    private func stopObservingScrollView() {
        if isObservingScrollView, let observedScrollView {
            observedScrollView.removeObserver(self, forKeyPath: "contentOffset")
        }
        isObservingScrollView = false
        observedScrollView = nil
    }

    private func bestScrollView(in controller: UITabBarController) -> UIScrollView? {
        guard let selected = controller.selectedViewController else { return nil }
        let visible = (selected as? UINavigationController)?.topViewController ?? selected
        guard let rootView = visible.viewIfLoaded, let window = rootView.window else { return nil }
        var candidates: [UIScrollView] = []
        collectScrollViews(from: rootView, into: &candidates)
        let minHeight = window.bounds.height * 0.35
        return candidates
            .filter { scrollView in
                guard !scrollView.isHidden, scrollView.alpha > 0.01 else { return false }
                // Vertically scrollable content only: this skips the
                // horizontal pagers and chip rows, whose content height
                // roughly equals their bounds height.
                guard scrollView.contentSize.height > scrollView.bounds.height + 40 else { return false }
                let frame = scrollView.convert(scrollView.bounds, to: window)
                return frame.height > minHeight && frame.intersects(window.bounds)
            }
            .max { lhs, rhs in
                visibleArea(of: lhs, in: window) < visibleArea(of: rhs, in: window)
            }
    }

    private func visibleArea(of scrollView: UIScrollView, in window: UIWindow) -> CGFloat {
        let frame = scrollView.convert(scrollView.bounds, to: window)
        let intersection = frame.intersection(window.bounds)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private func collectScrollViews(from view: UIView, into result: inout [UIScrollView]) {
        if let scrollView = view as? UIScrollView {
            result.append(scrollView)
        }
        for subview in view.subviews {
            collectScrollViews(from: subview, into: &result)
        }
    }

    // MARK: Scroll tracking

    override func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard keyPath == "contentOffset",
              let scrollView = object as? UIScrollView,
              scrollView === observedScrollView else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        handleContentOffsetChange(scrollView)
    }

    private func handleContentOffsetChange(_ scrollView: UIScrollView) {
        guard let controller = tabBarController,
              !controller.tabBar.isHidden,
              managesBottomBar else { return }
        let offsetY = scrollView.contentOffset.y
        let topOffsetY = -scrollView.adjustedContentInset.top
        defer { lastContentOffsetY = offsetY }

        if offsetY <= topOffsetY + 0.5 {
            accumulatedDelta = 0
            if barHidden {
                setBarHidden(false, animated: true)
            }
            return
        }

        let delta = offsetY - lastContentOffsetY
        if delta == 0 { return }
        if (delta > 0) != (accumulatedDelta > 0) {
            accumulatedDelta = 0
        }
        accumulatedDelta += delta

        switch behavior {
        case .onScrollDown, .automatic:
            if !barHidden,
               accumulatedDelta >= Self.hideThreshold,
               offsetY > topOffsetY + Self.topGuardDistance {
                setBarHidden(true, animated: true)
                accumulatedDelta = 0
            } else if barHidden, accumulatedDelta <= -Self.showThreshold {
                setBarHidden(false, animated: true)
                accumulatedDelta = 0
            }
        case .onScrollUp:
            if !barHidden,
               accumulatedDelta <= -Self.hideThreshold,
               offsetY > topOffsetY + Self.topGuardDistance {
                setBarHidden(true, animated: true)
                accumulatedDelta = 0
            } else if barHidden, accumulatedDelta >= Self.showThreshold {
                setBarHidden(false, animated: true)
                accumulatedDelta = 0
            }
        case .never:
            break
        }
    }

    // MARK: Show / hide

    private func setBarHidden(_ hidden: Bool, animated: Bool) {
        guard let controller = tabBarController else {
            barHidden = hidden
            return
        }
        let tabBar = controller.tabBar
        barHidden = hidden

        let barHeight = tabBar.bounds.height
        let windowBottomInset = controller.view.window?.safeAreaInsets.bottom ?? 0
        // The bar's contribution to the content safe area beyond the
        // home-indicator strip; reclaiming exactly this much lets the
        // content extend to where the bar's top edge used to be while
        // keeping the home-indicator inset, matching native behavior.
        let reclaim = max(0, barHeight - windowBottomInset)
        let navigationController = controller.selectedViewController as? UINavigationController
        let previousAdjusted = insetAdjustedNavigationController
        let previousReclaim = appliedSafeAreaReclaim

        // The animation closure is @Sendable in the current SDK, so it
        // captures only the (main-actor) UIKit objects and plain values;
        // the engine's own bookkeeping happens outside it.
        let apply: @Sendable () -> Void = {
            tabBar.transform = hidden
                ? CGAffineTransform(translationX: 0, y: barHeight)
                : .identity
            if hidden {
                navigationController?.additionalSafeAreaInsets.bottom -= reclaim
            } else {
                previousAdjusted?.additionalSafeAreaInsets.bottom += previousReclaim
            }
        }
        if hidden {
            insetAdjustedNavigationController = navigationController
            appliedSafeAreaReclaim = navigationController != nil ? reclaim : 0
        } else {
            insetAdjustedNavigationController = nil
            appliedSafeAreaReclaim = 0
        }
        if animated {
            UIView.animate(
                withDuration: Self.animationDuration,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                animations: apply
            )
        } else {
            apply()
        }
        tabBar.isUserInteractionEnabled = !hidden
    }
}

public extension View {
    func scrollEdgeEffectStyle(_ style: LegacyScrollEdgeEffectStyle?, for edges: Edge.Set) -> some View {
        modifier(LegacyScrollEdgeFadeModifier(style: style, edges: edges))
    }

    func scrollEdgeEffectHidden(_ hidden: Bool = true, for edges: Edge.Set = .all) -> some View {
        self
    }

    func safeAreaBar<Content: View>(
        edge: VerticalEdge,
        alignment: HorizontalAlignment = .center,
        spacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        safeAreaInset(edge: edge, alignment: alignment, spacing: spacing, content: content)
    }

    func tabBarMinimizeBehavior(_ behavior: LegacyTabBarMinimizeBehavior) -> some View {
        modifier(LegacyTabBarMinimizeModifier(behavior: behavior))
    }
}
