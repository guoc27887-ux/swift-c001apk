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
                    UIColor.white.withAlphaComponent(dark ? 0.16 : 0.30).cgColor,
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
                edgeGradient(alpha: dark ? 0.30 : 0.18),
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: 10),
                options: []
            )
            // Bottom edge (rises upward, slightly stronger — the glass
            // appears to sit on the content below it).
            cg.drawLinearGradient(
                edgeGradient(alpha: dark ? 0.38 : 0.26),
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
    public static let blurIntensity: CGFloat = 1.0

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

    deinit {
        // The blur animator is deliberately left paused mid-animation
        // (fractionComplete scrubbed to blurIntensity). A
        // UIViewPropertyAnimator that is deallocated while still active
        // throws inside -[UIViewPropertyAnimator dealloc], which aborts
        // the process — this fired on device (2026-12-03, crash log
        // C001APK-2026-12-03-083855.ips) when a backdrop view was released
        // during a timer callback ~1.6s after launch. Stop and finish the
        // animator here, while the ivars are still alive, so teardown is
        // safe no matter who releases the view.
        if let animator = blurAnimator, animator.state != .inactive {
            animator.stopAnimation(true)
            animator.finishAnimation(at: .current)
        }
    }

    // This view is a pure background stack (blur + fill + painted rim):
    // it must NEVER become a touch target, in any placement. The tab bar
    // engine inserts it inside the UITabBar as the bar's glass
    // background; the SwiftUI representable uses it behind capsules and
    // toasts. Every layer already disables user interaction, and the
    // overrides below make interception structurally impossible even if
    // a flag is flipped or the view lands above the controls it backs:
    // hit testing skips this view and its whole subtree unconditionally.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        false
    }

    private func configureLayers() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        blurView.frame = bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.isUserInteractionEnabled = false
        addSubview(blurView)

        // Dynamic fill: adapts to light/dark without trait bookkeeping.
        fillView.backgroundColor = UIColor { traits in
            switch traits.userInterfaceStyle {
            case .dark:
                return UIColor(white: 0.07, alpha: 0.28)
            default:
                return UIColor(white: 1.0, alpha: 0.20)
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

    /// Installs the blur effect. Runs once, when the view first lands in
    /// a window. ios18.17: the previous paused-animator scrub trick
    /// silently left the effect scrubbed to ~0 on device — the fill and
    /// rim painted but no blur ever showed (user screenshots 2026-12-04:
    /// capsules rendered solid white over photos). The effect is now set
    /// directly at full strength; no animator is involved.
    private func configureBlurIfNeeded() {
        guard !blurConfigured else { return }
        blurConfigured = true
        blurView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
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

// MARK: - Tab bar minimize diagnostics (ios18.6, extended ios18.7, ios18.8, ios18.9, ios18.10)

/// Live snapshot of the tab bar minimize engine's internals, rendered
/// as a small read-only text block under the minimize toggle in
/// Settings ("底栏随页面滑动自动收起").
///
/// Why this exists: three on-device builds in a row failed silently in
/// three different ways (the observation chain latched onto a scroll
/// view whose offset never changes; the interaction flag desynced and
/// killed tab taps; the drive signal never reached the handler at
/// all), and with no iOS device available locally there was no way to
/// tell which stage of the pipeline was dead. The engine therefore
/// publishes its vital signs here — whether it attached, whether it
/// found the tab bar controller, whether the bar qualifies as a
/// bottom bar, how many scroll views it is polling, the last offset
/// and delta it saw, the current bar translation, and how often its
/// housekeeping tick and frame drive loop have run. One screenshot of
/// the settings page identifies the dead stage. Everything is written
/// from the main thread only (the engine never leaves it); the
/// settings page polls the summary while it is visible.
final class LegacyTabBarDiagnostics {
    /// All access happens on the main thread (the engine never leaves
    /// it, the settings page reads on it), hence the explicit
    /// concurrency opt-out — the same pattern as the engine's KVO
    /// context token below.
    nonisolated(unsafe) static let shared = LegacyTabBarDiagnostics()

    var engineAttached = false
    var tabBarControllerFound = false
    var bottomBarEligible = false
    var trackedScrollViewCount = 0
    var lastOffsetY: CGFloat = 0
    var lastDy: CGFloat = 0
    var translation: CGFloat = 0
    /// ios18.7: the offset actually read back from the visible bar
    /// view's transform after the applier consumed the shared store,
    /// plus that view's class name. If 当前位移 moves but 应用位移
    /// does not, the applier lost its target; if both move but the
    /// on-screen bar does not, the applier latched onto the wrong
    /// view and 目标 names it.
    /// ios18.8: 目标 also carries the target's resting frame in
    /// window coordinates, and reads 未找到 when the locator holds
    /// nothing — the ios18.7 device run grabbed a settings-list cell
    /// (ListCollectionViewCell) whose geometry happened to qualify,
    /// and both numbers moved while the real bar stayed put.
    /// ios18.9: 目标 also names how the target was located
    /// (hitTest/文本); when nothing is held, it carries the hit-test
    /// probes' hit class names instead, so one screenshot shows what
    /// the window's own hit testing found at the five tab positions.
    /// ios18.10: 目标's method can also be hitTest-栏 (the probe
    /// hits converged on a real UITabBar), and 命中栏 names that
    /// bar — its class, its resting frame, and whether it is the
    /// tab bar controller's own bar — or 无 when no probe landed
    /// on any bar. The ios18.9 device run's probes hit
    /// UITabBarButton at all five positions and every hit was
    /// discarded; this field exists so the next screenshot shows
    /// WHICH bar those buttons belong to.
    var appliedTranslation: CGFloat = 0
    var targetViewName = "未找到"
    var targetFrame: CGRect?
    var targetMethod = ""
    var probeSummary = ""
    var hitBarSummary = "无"
    /// ios18.11: capsule glass state (未装 / 已装 / 已装+选中N).
    var glassSummary = "未装"
    var tickCount = 0
    var driveTickCount = 0
    var resetCount = 0

    private init() {}

    var summary: String {
        func yn(_ value: Bool) -> String { value ? "是" : "否" }
        func num(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        let targetText: String = {
            if targetViewName == "未找到", !probeSummary.isEmpty {
                return "未找到（探针命中：\(probeSummary)）"
            }
            if !targetMethod.isEmpty {
                return "\(targetViewName)（方式 \(targetMethod)）"
            }
            return targetViewName
        }()
        var text = "底栏诊断（ios18.18）：挂载 \(yn(engineAttached)) · 找到Tab控制器 \(yn(tabBarControllerFound))"
            + " · 底部栏 \(yn(bottomBarEligible)) · 轮询滚动视图 \(trackedScrollViewCount) 个"
            + " · tick \(tickCount) · 驱动帧 \(driveTickCount) · 重置 \(resetCount)"
            + " · 最近offsetY \(num(lastOffsetY)) · 最近dy \(num(lastDy)) · 当前位移 \(num(translation))"
            + " · 应用位移 \(num(appliedTranslation)) · 目标 \(targetText)"
            + " · 命中栏 \(hitBarSummary)"
            + " · 玻璃 \(glassSummary)"
        if let frame = targetFrame {
            text += " · frame \(num(frame.origin.x)),\(num(frame.origin.y)),\(num(frame.width)),\(num(frame.height))"
        }
        return text
    }
}

// MARK: - Tab bar translation store & visible-bar applier (ios18.7, locator ios18.8, hit-test ios18.9, bar route ios18.10)

/// Shared translation state between the minimize engine and the
/// applier that moves the bar the user actually sees.
///
/// The engine is the only writer of `translation`; the applier is
/// the only consumer, invoked synchronously from `didSet` — which is
/// what lets the snap animation work: when the engine sets the value
/// inside a `UIView.animate` block, the applier sets the bar view's
/// transform inside the same block and UIKit animates it, while a
/// set outside any animation block applies immediately, giving the
/// 1:1 follow-the-finger motion. The applier reads the bar's actual
/// transform back into `appliedTranslation` after every application,
/// so Settings can show both numbers side by side.
///
/// Hand-rolled rather than Combine/`ObservableObject` for the same
/// reason as `LegacyTabBarDiagnostics` above: everything here is
/// main-thread only, and this SDK's main-actor isolation rules make
/// the framework routes fight the UIKit engine code. The
/// `@unchecked Sendable` conformance exists so the value can be
/// captured by the snap animation's `@Sendable` closure.
final class LegacyTabBarTranslationStore: @unchecked Sendable {
    nonisolated(unsafe) static let shared = LegacyTabBarTranslationStore()

    var translation: CGFloat = 0 {
        didSet {
            guard translation != oldValue else { return }
            onTranslationChanged?(translation)
        }
    }
    var appliedTranslation: CGFloat = 0
    var onTranslationChanged: ((CGFloat) -> Void)?

    private init() {}
}

/// Applies the shared store's translation to the tab bar the user
/// actually sees — which is NOT `UITabBarController.tabBar`.
///
/// What the ios18.6 diagnostics proved on a real device: the engine's
/// numbers were all correct (offsetY climbed as the user scrolled,
/// the computed translation rose to 71.7 of ~83) while the visible
/// bar did not move a single point. Pixel-measuring the user's own
/// screenshots explains why. The classic `UITabBar` the engine has
/// been transforming is 430pt wide, 83pt tall, flush with the screen
/// edges and the bottom of the window. The bar on screen is a
/// floating capsule: ~414pt wide starting ~8pt in from the left edge,
/// ~70pt tall, its bottom edge ~12pt above the bottom of the screen.
/// They are two different objects. The visible capsule is the
/// `TabView`'s own chrome (`.sidebarAdaptable` renders it in the
/// hosting hierarchy); the app has no SwiftUI handle on it — there
/// is no custom tab bar view anywhere in the app's sources — so the
/// capsule is located in the window's view hierarchy by its geometry
/// and transformed directly. UIKit hit testing follows the
/// transform, so a sunk capsule cannot be tapped and a partially
/// shown one stays tappable exactly where it is visible — the
/// property the ios18.5 fix established, preserved here.
///
/// ios18.8 locator: identity, not geometry. The ios18.7 build's
/// diagnostics came back with 当前位移 and 应用位移 in perfect
/// agreement at 59.3 — and 目标 naming a ListCollectionViewCell.
/// The locator had grabbed a settings-list cell whose resting frame
/// happened to fit the geometry window, then faithfully transformed
/// it while the real capsule never moved. A frame that merely looks
/// like the bar is not the bar, so the locator now proves identity:
///   * Hard exclusions: table/collection cells and any subclass
///     (checked by type and by class name); anything inside a
///     UIScrollView subtree (the scan prunes scroll subtrees
///     outright — the capsule floats above content, it is never
///     inside it); and a cached target caught moving with the
///     content while it scrolls (a chrome layer's window position
///     is constant — only our own transform may move it, and the
///     probe compares resting frames, which a view's own transform
///     does not shift).
///   * Positive identity: a visible, shallow descendant of the
///     window whose subtree carries at least three of the root tab
///     titles as label text or accessibility labels, on top of the
///     ios18.7 geometry window.
///   * No fallback: when nothing passes everything, nothing is
///     grabbed — 应用位移 stays 0 and 目标 reads 未找到.
/// The cached target is revalidated against every rule on every
/// housekeeping tick; a target that stops qualifying is restored
/// to identity and dropped before any new scan runs.
///
/// ios18.9 locator: hit testing first, identity as fallback. The
/// ios18.8 build's diagnostics came back 目标 未找到 with the
/// engine shut down entirely (see the engine's ios18.9 note): the
/// identity gate rejected the real capsule too — SwiftUI's chrome
/// does not expose its titles as label text or view accessibility
/// labels in the view subtree (the accessibility tree is not the
/// view tree), so three matching titles never materialise. The
/// primary locator now probes `UIWindow.hitTest` at the five tab
/// positions: the capsule is tappable chrome floating above the
/// content, so whatever receives the touch there is part of it,
/// and the capsule is the outermost ancestor of the hit view that
/// carries the capsule's resting frame — the same
/// outermost-of-equal-frames rule the identity scan applies. The
/// ios18.8 identity scan survives unchanged as the fallback for
/// when the probes converge on nothing. Full locate attempts are
/// throttled to one per 30 calls while nothing is held; a cached
/// target is still revalidated every tick, by the method that
/// found it (hit-test targets are re-probed, text targets are
/// re-checked for their titles).
///
/// ios18.10 locator: the bar route. The ios18.9 build's
/// diagnostics came back with the decoupling proven working
/// (scroll views tracked, the store's translation at 41.0) and
/// 目标 still 未找到 — because all five probes hit
/// UITabBarButton, and the ios18.9 exclusion voided every hit
/// that landed inside a UITabBar. The visible bar's buttons ARE
/// some UITabBar's buttons; the open question is only WHICH bar.
/// A probe hit on a tab bar button is therefore no longer void:
/// it walks up to the UITabBar that owns it (the hit bar),
/// diagnostics record that bar's frame and whether it is the
/// controller's own, and when at least three probes converge on
/// the same hit bar the bar route wins — an intermediate ancestor
/// between button and bar that satisfies the capsule geometry is
/// preferred as the target, otherwise the bar itself is the
/// target (a real bar need not float: it may be 430×83 and flush,
/// drawing its visible background inset, exactly like the
/// controller's bar the ios18.6 engine used to push). Only when
/// the bar route finds no convergence do the ios18.9 geometric
/// route and then the ios18.8 identity scan run.
private final class LegacyTabBarCapsuleApplier {
    private(set) weak var capsuleView: UIView?
    /// Points the capsule must travel to clear the screen's bottom
    /// edge completely: its height plus the gap below it, plus a
    /// small margin. Recomputed whenever the capsule is (re)located.
    private(set) var travelDistance: CGFloat = 0

    /// Motion probe for the cached target: its resting frame and
    /// the engine's last-seen scroll offset at the moment that frame
    /// was recorded. If the offset witness later changes while the
    /// resting origin moves with it, the "capsule" is content.
    private var probeFrame: CGRect?
    private var probeOffsetWitness: CGFloat?

    /// How the held target was located: "hitTest-栏" (the bar
    /// route), "hitTest" (the geometric route) or "文本".
    /// Revalidation follows the method (see `revalidate`).
    private var targetMethod = ""
    /// The UITabBar that owned the probe hits a bar-route target
    /// came from (ios18.10): the bar itself when the bar is the
    /// target, its owner when the target is an intermediate
    /// ancestor between button and bar. The re-probe accepts hits
    /// landing anywhere inside this bar's subtree — the visible
    /// buttons live in the bar even when the adopted target wraps
    /// only some of them.
    private weak var targetBar: UITabBar?
    /// ios18.11 capsule glass (WCTabBarGlass recipe): a real
    /// LegacyGlassBackdropUIView installed INSIDE the adopted
    /// capsule as its bottom subview, the capsule's own background
    /// plates hidden while it is installed, and a selection pill
    /// riding above the backdrop under the buttons. All three are
    /// children of the capsule, so the minimize transform carries
    /// them with the bar — nothing to re-sync per frame except the
    /// pill's target button.
    private weak var glassBackdrop: LegacyGlassBackdropUIView?
    private weak var selectionPill: UIView?
    private var glassFrame: CGRect = .zero
    private var hiddenPlates: [(view: UIView, wasHidden: Bool)] = []
    private var savedBarAppearance: (standard: UITabBarAppearance, scrollEdge: UITabBarAppearance?)?
    private var pillIndex = -1
    /// Full-scan throttle (ios18.9): while nothing is held, a full
    /// locate attempt (hit-test probes + identity scan) runs at
    /// most once every `fullScanInterval` locate calls. Zeroed by
    /// `releaseTarget`, so a target lost to revalidation is
    /// rescanned in the same call, exactly as before; only the
    /// nothing-held steady state is throttled.
    private var locateCallCount = 0
    private static let fullScanInterval = 30

    private var store: LegacyTabBarTranslationStore { .shared }
    private var diag: LegacyTabBarDiagnostics { .shared }

    /// The root tab titles (`RootTab.title`). The capsule's buttons
    /// carry these as their labels; a candidate's subtree must match
    /// at least three distinct titles to be considered the bar.
    private static let tabTitles: Set<String> = ["首页", "分区", "刷动态", "我的", "搜索", "关注"]
    /// Window-hierarchy depth ceiling for the capsule: the chrome
    /// sits a few levels under the window, while page content — and
    /// the cells inside it — sits far deeper.
    private static let maxDepth = 9

    func start() {
        store.onTranslationChanged = { [weak self] value in
            self?.apply(value)
        }
        apply(store.translation)
    }

    func stop() {
        store.onTranslationChanged = nil
        releaseTarget(restore: true)
    }

    /// Drop the held target, optionally restoring its transform
    /// first so a view we should never have touched (or no longer
    /// may touch) is left exactly as it was found.
    private func releaseTarget(restore: Bool) {
        removeGlass()
        if restore, let capsule = capsuleView, capsule.transform.ty != 0 {
            capsule.transform = .identity
        }
        capsuleView = nil
        travelDistance = 0
        probeFrame = nil
        probeOffsetWitness = nil
        targetMethod = ""
        targetBar = nil
        locateCallCount = 0
        store.appliedTranslation = 0
        diag.targetViewName = "未找到"
        diag.targetFrame = nil
        diag.targetMethod = ""
    }

    /// Locate (or revalidate) the visible floating bar in the given
    /// window. Returns whether a qualifying capsule is currently
    /// held. Called from the engine's 4 Hz housekeeping tick: the
    /// cached target is revalidated on every tick, and a full locate
    /// attempt only runs when there is no valid cache — throttled to
    /// one attempt per `fullScanInterval` calls while nothing is
    /// held, so the nothing-found steady state does not re-probe and
    /// re-scan the whole window four times a second. A target that
    /// fails revalidation is restored and dropped, and its release
    /// zeroes the throttle, so the rescan happens in the same call.
    /// A full attempt tries the hit-test probes first — the
    /// ios18.10 bar route, then the ios18.9 geometric route — and
    /// the ios18.8 identity scan last; when all find nothing that
    /// passes every rule, nothing is grabbed.
    @discardableResult
    func locate(in window: UIWindow?, classicTabBar: UITabBar) -> Bool {
        guard let window else { return false }
        if let capsule = capsuleView {
            if revalidate(capsule, in: window, classicTabBar: classicTabBar) {
                syncGlass()
                return true
            }
            releaseTarget(restore: true)
        }

        locateCallCount += 1
        guard (locateCallCount - 1) % Self.fullScanInterval == 0 else {
            return false
        }

        if let hit = locateByProbes(in: window, classicTabBar: classicTabBar) {
            adopt(hit.view, frame: hit.frame, in: window, method: hit.method, bar: hit.bar)
            return true
        }
        if let scanned = locateByIdentityScan(in: window, classicTabBar: classicTabBar) {
            adopt(scanned.view, frame: scanned.frame, in: window, method: "文本")
            return true
        }
        diag.targetViewName = "未找到"
        diag.targetFrame = nil
        diag.targetMethod = ""
        return false
    }

    /// Adopt a freshly located capsule: cache it, size the travel
    /// distance from its resting frame, publish diagnostics, seed
    /// the motion probe, and bring the view to the store's current
    /// translation at once — a capsule (re)created while the engine
    /// holds a translation starts at identity.
    private func adopt(_ view: UIView, frame: CGRect, in window: UIWindow, method: String, bar: UITabBar? = nil) {
        capsuleView = view
        targetMethod = method
        targetBar = bar
        travelDistance = frame.height + (window.bounds.height - frame.maxY) + 2
        diag.targetViewName = Self.shortClassName(of: view)
        diag.targetMethod = method
        diag.targetFrame = frame
        probeFrame = frame
        probeOffsetWitness = diag.lastOffsetY
        installGlass(on: view, windowFrame: frame, in: window)
        apply(store.translation)
    }

    /// The ios18.8 identity scan, unchanged: candidates must pass
    /// the geometry window AND the identity rules, and among a
    /// wrapper and the view it wraps the outermost wins, so siblings
    /// that belong to the same visual group (a background plate, a
    /// shadow layer) move together with the buttons.
    private func locateByIdentityScan(in window: UIWindow, classicTabBar: UITabBar) -> (view: UIView, frame: CGRect)? {
        var candidates: [(view: UIView, frame: CGRect, titles: Int, depth: Int)] = []
        collectCandidates(from: window, window: window, classicTabBar: classicTabBar, depth: 0, into: &candidates)
        let outermost = candidates.filter { candidate in
            !candidates.contains { other in
                other.view !== candidate.view
                    && candidate.view.isDescendant(of: other.view)
                    && framesMatch(candidate.frame, other.frame)
            }
        }
        guard let best = outermost.max(by: { lhs, rhs in
            if lhs.titles != rhs.titles { return lhs.titles < rhs.titles }
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            return lhs.frame.width * lhs.frame.height < rhs.frame.width * rhs.frame.height
        }) else {
            return nil
        }
        return (best.view, best.frame)
    }

    // MARK: Hit-test location (ios18.9, bar route ios18.10)

    /// Primary locator: ask the window's own hit testing what sits
    /// at the five tab positions (x at 10/30/50/70/90% of the width,
    /// y on the bar's vertical centre line — screen height minus
    /// the bottom safe area minus 35pt). Every probe's hit class
    /// name — void ones included, "空" for no hit — is published
    /// to diagnostics, so a 未找到 screenshot still shows what the
    /// window found at the tab positions. The hits then vote, in
    /// route order:
    ///
    /// 1. Bar route (ios18.10): a hit that belongs to a UITabBar —
    ///    a UITabBarButton or anything else inside one — votes for
    ///    that bar (the hit bar). When at least three probes
    ///    converge on the same hit bar, the target is an
    ///    intermediate ancestor between a button and the bar that
    ///    satisfies the capsule geometry, when one exists (the
    ///    most-agreed such ancestor wins); otherwise the bar
    ///    itself, which is NOT required to satisfy the floating
    ///    geometry — it may be flush with the screen edges and
    ///    draw its visible background inset.
    /// 2. Geometric route (ios18.9): a hit that belongs to no tab
    ///    bar votes for its capsule ancestor (see
    ///    `capsuleAncestor`); at least three probes must converge
    ///    on the same ancestor.
    ///
    /// A probe that lands on content (a scroll view, a cell) is
    /// void in both routes — no chrome covers that point.
    private func locateByProbes(in window: UIWindow, classicTabBar: UITabBar) -> (view: UIView, frame: CGRect, method: String, bar: UITabBar?)? {
        let bounds = window.bounds
        let probeY = bounds.height - window.safeAreaInsets.bottom - 35
        let fractions: [CGFloat] = [0.1, 0.3, 0.5, 0.7, 0.9]
        var summaries: [String] = []
        var barVotes: [(bar: UITabBar, hit: UIView)] = []
        var geometryVotes: [(view: UIView, frame: CGRect)] = []
        for fraction in fractions {
            let point = CGPoint(x: bounds.width * fraction, y: probeY)
            guard let hit = window.hitTest(point, with: nil) else {
                summaries.append("空")
                continue
            }
            summaries.append(Self.shortClassName(of: hit))
            if Self.isContentExcluded(hit) { continue }
            if let bar = Self.owningTabBar(of: hit) {
                barVotes.append((bar: bar, hit: hit))
                continue
            }
            if let candidate = capsuleAncestor(of: hit, in: window) {
                geometryVotes.append(candidate)
            }
        }
        diag.probeSummary = summaries.joined(separator: "/")
        publishHitBar(barVotes, in: window, classicTabBar: classicTabBar)

        // Bar route: at least three probes on the same bar.
        var winningBar: UITabBar?
        var winningHits: [UIView] = []
        for vote in barVotes {
            let hits = barVotes.filter { $0.bar === vote.bar }.map { $0.hit }
            if hits.count > winningHits.count {
                winningBar = vote.bar
                winningHits = hits
            }
        }
        if let bar = winningBar, winningHits.count >= 3 {
            var intermediates: [(view: UIView, frame: CGRect)] = []
            for hit in winningHits {
                if let candidate = capsuleAncestor(of: hit, in: window, below: bar) {
                    intermediates.append(candidate)
                }
            }
            var bestIntermediate: (view: UIView, frame: CGRect, count: Int)?
            for candidate in intermediates {
                let count = intermediates.filter { $0.view === candidate.view }.count
                if bestIntermediate == nil || count > bestIntermediate!.count {
                    bestIntermediate = (candidate.view, candidate.frame, count)
                }
            }
            if let intermediate = bestIntermediate {
                return (intermediate.view, intermediate.frame, "hitTest-栏", bar)
            }
            if let frame = restingFrame(of: bar, in: window) {
                return (bar, frame, "hitTest-栏", bar)
            }
        }

        // Geometric route: at least three probes on the same
        // capsule ancestor.
        var winner: (view: UIView, frame: CGRect, count: Int)?
        for vote in geometryVotes {
            let count = geometryVotes.filter { $0.view === vote.view }.count
            if winner == nil || count > winner!.count {
                winner = (vote.view, vote.frame, count)
            }
        }
        if let best = winner, best.count >= 3 {
            return (best.view, best.frame, "hitTest", nil)
        }
        return nil
    }

    /// Publish the 命中栏 diagnostics: the bar the most probes
    /// landed on, its resting frame in window coordinates, and
    /// whether it is the tab bar controller's own bar — the three
    /// facts that separate "the visible bar is a second UITabBar"
    /// from "the visible bar IS the controller's bar". Reads 无
    /// when no probe landed on any bar.
    private func publishHitBar(_ votes: [(bar: UITabBar, hit: UIView)], in window: UIWindow, classicTabBar: UITabBar) {
        guard !votes.isEmpty else {
            diag.hitBarSummary = "无"
            return
        }
        var bestBar = votes[0].bar
        var bestCount = 0
        for vote in votes {
            let count = votes.filter { $0.bar === vote.bar }.count
            if count > bestCount {
                bestCount = count
                bestBar = vote.bar
            }
        }
        func num(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        let frameText: String
        if let frame = restingFrame(of: bestBar, in: window) {
            frameText = "\(num(frame.origin.x)),\(num(frame.origin.y)),\(num(frame.width)),\(num(frame.height))"
        } else {
            frameText = "无frame"
        }
        diag.hitBarSummary = "\(Self.shortClassName(of: bestBar)) \(frameText) 控制器栏 \(bestBar === classicTabBar ? "是" : "否")"
    }

    /// The UITabBar that owns a probe hit: the hit itself or its
    /// nearest UITabBar ancestor, or nil when the hit is not part
    /// of any tab bar.
    private static func owningTabBar(of hit: UIView) -> UITabBar? {
        var current: UIView? = hit
        while let node = current {
            if let bar = node as? UITabBar { return bar }
            current = node.superview
        }
        return nil
    }

    /// Walk up from a hit view to its capsule ancestor: the first
    /// ancestor whose resting frame passes the geometry window,
    /// then further up while ancestors carry that same frame — the
    /// outermost of the equal-frame group, so a background plate or
    /// shadow layer wrapping the buttons moves together with them.
    /// Ancestors with a different (larger) frame never replace it.
    /// The walk stops at the window — or, when `below` is given
    /// (the bar route's intermediate-ancestor search), just below
    /// that view, so the bar itself and anything above it are
    /// never nominated here.
    private func capsuleAncestor(of hit: UIView, in window: UIWindow, below stop: UIView? = nil) -> (view: UIView, frame: CGRect)? {
        var candidate: (view: UIView, frame: CGRect)?
        var current: UIView? = hit
        while let node = current, node !== window, node !== stop {
            if let frame = restingFrame(of: node, in: window), qualifies(frame, in: window) {
                if let held = candidate {
                    if framesMatch(frame, held.frame) {
                        candidate = (node, frame)
                    }
                } else {
                    candidate = (node, frame)
                }
            }
            current = node.superview
        }
        return candidate
    }

    /// A probe (or re-probe) hit is void when it lands on content —
    /// a scroll view or a cell, itself or any ancestor: no chrome
    /// covers that point. ios18.10: landing inside a UITabBar is
    /// NOT void — the ios18.9 rule that discarded classic-bar hits
    /// discarded the visible bar's own buttons on device, so bar
    /// hits are routed by `locateByProbes` instead of excluded.
    private static func isContentExcluded(_ hit: UIView) -> Bool {
        isCell(hit) || isInsideScrollView(hit)
    }

    /// Full per-tick revalidation of the cached target: same window,
    /// still visible, identity still satisfied — by the method that
    /// located it: a text-located target must keep carrying its
    /// titles and its capsule geometry; a hit-test-located target
    /// must keep receiving the probes; a bar-route target
    /// (ios18.10) must keep receiving the probes but is exempt from
    /// the floating-capsule geometry — a real tab bar may sit flush
    /// with the screen edges. Every method then faces the motion
    /// probe: its resting origin must not have travelled with the
    /// content while the engine's scroll-offset witness moved. Any
    /// failure releases the target.
    private func revalidate(_ capsule: UIView, in window: UIWindow, classicTabBar: UITabBar) -> Bool {
        guard capsule.window === window,
              !capsule.isHidden, capsule.alpha > 0.01,
              let frame = restingFrame(of: capsule, in: window) else {
            return false
        }
        switch targetMethod {
        case "hitTest-栏":
            // ios18.18: when the adopted target IS the tab bar
            // controller's own bar, identity is the proof — that bar
            // cannot be confused with content, it outlives every
            // push/pop re-layout, and re-probing it mid-scroll only
            // risks dropping the one target that cannot be lost.
            // Intermediate wrappers between button and bar still
            // face the re-probe: they can be SwiftUI chrome that a
            // navigation rebuild replaces.
            if capsule !== classicTabBar {
                guard probeReprobe(capsule, restingFrame: frame, in: window) else {
                    return false
                }
            }
        case "hitTest":
            guard qualifies(frame, in: window),
                  probeReprobe(capsule, restingFrame: frame, in: window) else {
                return false
            }
        default:
            guard qualifies(frame, in: window),
                  identityCheck(capsule, in: window, classicTabBar: classicTabBar) else {
                return false
            }
        }
        let witness = diag.lastOffsetY
        if let probe = probeFrame, let probeWitness = probeOffsetWitness {
            if abs(witness - probeWitness) > 2 {
                // Content scrolled since the probe frame was taken:
                // a chrome layer's resting origin cannot have moved.
                guard abs(frame.origin.y - probe.origin.y) <= 2 else { return false }
                probeFrame = frame
                probeOffsetWitness = witness
            }
        } else {
            probeFrame = frame
            probeOffsetWitness = witness
        }
        travelDistance = frame.height + (window.bounds.height - frame.maxY) + 2
        diag.targetViewName = Self.shortClassName(of: capsule)
        diag.targetMethod = targetMethod
        diag.targetFrame = frame
        return true
    }

    /// Re-probe a hit-test-located target: recompute the probe
    /// points from its resting frame plus the transform currently
    /// applied to it, and require a majority of the usable probes
    /// to land inside the target's subtree — or, for a bar-route
    /// target (ios18.10), inside the subtree of the bar that owns
    /// it: the visible buttons live in the bar even when the
    /// adopted target is an intermediate wrapper between button
    /// and bar, or the bar itself. A probe is usable when it hits
    /// anything but content (scroll views and cells are void, as
    /// in `locateByProbes`). When the target's centre has been
    /// translated to or past the window's bottom edge the probes
    /// cannot be computed — the bar is legitimately sunk — and
    /// the motion probe above remains the guard.
    private func probeReprobe(_ capsule: UIView, restingFrame frame: CGRect, in window: UIWindow) -> Bool {
        let applied = capsule.transform.ty
        if frame.midY + applied >= window.bounds.height { return true }
        let fractions: [CGFloat] = [0.1, 0.3, 0.5, 0.7, 0.9]
        var inside = 0
        var usable = 0
        for fraction in fractions {
            let point = CGPoint(x: frame.minX + frame.width * fraction, y: frame.midY + applied)
            guard let hit = window.hitTest(point, with: nil) else { continue }
            if Self.isContentExcluded(hit) { continue }
            usable += 1
            if hit === capsule || hit.isDescendant(of: capsule) {
                inside += 1
            } else if let bar = targetBar, hit.isDescendant(of: bar) {
                inside += 1
            }
        }
        return usable > 0 && inside * 2 > usable
    }

    /// Re-assert the store's value on the capsule (called every
    /// display-link frame outside a snap): if anything else —
    /// SwiftUI's own layout of its chrome, say — rewrites the
    /// capsule's transform, the bar cannot silently drift back to
    /// shown while the engine believes it is sunk.
    func reassert() {
        guard let capsule = capsuleView else { return }
        let target = store.translation
        if capsule.transform.ty != target {
            capsule.transform = target > 0
                ? CGAffineTransform(translationX: 0, y: target)
                : .identity
        }
        store.appliedTranslation = capsule.transform.ty
    }

    func cancelAnimations() {
        capsuleView?.layer.removeAllAnimations()
    }

    private func apply(_ value: CGFloat) {
        guard let capsule = capsuleView else {
            store.appliedTranslation = 0
            return
        }
        capsule.transform = value > 0
            ? CGAffineTransform(translationX: 0, y: value)
            : .identity
        store.appliedTranslation = capsule.transform.ty
    }

    // MARK: Capsule discovery

    /// The view's frame in window coordinates as it would be with
    /// no transform of its own: derived from `center` (which a
    /// view's own transform does not move) and `bounds`, so the
    /// geometry checks stay meaningful while the capsule is sunk.
    private func restingFrame(of view: UIView, in window: UIWindow) -> CGRect? {
        guard let superview = view.superview else { return nil }
        let center = window.convert(view.center, from: superview)
        let size = view.bounds.size
        return CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func qualifies(_ frame: CGRect, in window: UIWindow) -> Bool {
        let bounds = window.bounds
        guard frame.height >= 40, frame.height <= 110 else { return false }
        guard frame.width >= bounds.width * 0.75 else { return false }
        guard frame.minX >= -2, frame.minX <= 40 else { return false }
        guard frame.minY > bounds.height * 0.6 else { return false }
        // Floating, not flush: the classic bar's bottom gap is 0,
        // which is exactly what keeps it out of the candidate set.
        let bottomGap = bounds.height - frame.maxY
        guard bottomGap >= 2, bottomGap <= 48 else { return false }
        return true
    }

    private func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 3 && abs(lhs.minY - rhs.minY) <= 3
            && abs(lhs.width - rhs.width) <= 3 && abs(lhs.height - rhs.height) <= 3
    }

    /// Scan the window for the capsule. Subtrees that cannot
    /// contain it are pruned, not descended into: scroll views
    /// (the capsule floats above content, never inside it), cells,
    /// and the classic bar. Every surviving view must pass the
    /// geometry window AND the identity check before it is even a
    /// candidate — geometry alone no longer nominates anything.

    // MARK: Capsule glass (ios18.11, WCTabBarGlass recipe)

    /// Step 1+2 of the recipe: hollow the adopted capsule out and
    /// lay a layered glass plate in it. The plate is the existing
    /// four-layer LegacyGlassBackdropUIView (animator-frozen ultra
    /// thin blur, translucent fill, tint, pre-rendered rim/shadow
    /// textures — the rim texture carries the edge highlight and
    /// top sheen, the equivalent of WCTabBarGlass's embedded rim
    /// artwork), clipped to the capsule's rounded shape. The
    /// capsule's own background plates — subviews that cover the
    /// glass area but hold no tab button — are hidden for as long
    /// as the glass is installed and restored on release. When the
    /// adopted target IS a UITabBar, its appearance background is
    /// cleared the same way WCTabBarGlass clears the system
    /// appearance, so the plate is the only blur in the bar.
    private func installGlass(on capsule: UIView, windowFrame: CGRect, in window: UIWindow) {
        removeGlass()
        let local = capsule.convert(windowFrame, from: window)
        guard local.width > 40, local.height > 30 else {
            diag.glassSummary = "已装-跳过(几何)"
            return
        }
        glassFrame = local
        if let bar = capsule as? UITabBar {
            savedBarAppearance = (bar.standardAppearance, bar.scrollEdgeAppearance)
            let clear = (bar.standardAppearance.copy() as? UITabBarAppearance) ?? UITabBarAppearance()
            clear.configureWithTransparentBackground()
            bar.standardAppearance = clear
            bar.scrollEdgeAppearance = clear
            bar.backgroundColor = .clear
        }
        let backdrop = LegacyGlassBackdropUIView(frame: local)
        backdrop.layer.cornerRadius = local.height / 2
        backdrop.clipsToBounds = true
        capsule.insertSubview(backdrop, at: 0)
        glassBackdrop = backdrop
        let pill = UIView()
        pill.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.16)
                : UIColor(white: 0.0, alpha: 0.07)
        }
        pill.layer.cornerRadius = max(0, (local.height - 10) / 2)
        pill.isUserInteractionEnabled = false
        pill.isHidden = true
        capsule.insertSubview(pill, aboveSubview: backdrop)
        selectionPill = pill
        for sub in capsule.subviews where sub !== backdrop && sub !== pill {
            guard !Self.subtreeContainsTabButton(sub) else { continue }
            let f = sub.frame
            if f.width >= local.width * 0.9, f.height >= local.height * 0.85 {
                hiddenPlates.append((sub, sub.isHidden))
                sub.isHidden = true
            }
        }
        diag.glassSummary = "已装"
        syncGlass()
    }

    private func removeGlass() {
        for (view, wasHidden) in hiddenPlates { view.isHidden = wasHidden }
        hiddenPlates = []
        if let bar = capsuleView as? UITabBar, let saved = savedBarAppearance {
            bar.standardAppearance = saved.standard
            bar.scrollEdgeAppearance = saved.scrollEdge
        }
        savedBarAppearance = nil
        glassBackdrop?.removeFromSuperview()
        glassBackdrop = nil
        selectionPill?.removeFromSuperview()
        selectionPill = nil
        pillIndex = -1
        glassFrame = .zero
        diag.glassSummary = "未装"
    }

    /// Per-tick glass upkeep while a capsule is held: only the
    /// selection pill moves. It tracks the selected tab button
    /// (UIControl.isSelected on the button, with the owning bar's
    /// selectedItem as fallback), laid out inside the glass frame;
    /// index changes animate, drift corrections do not.
    private func syncGlass() {
        guard let capsule = capsuleView, let pill = selectionPill,
              glassFrame != .zero else { return }
        var buttons: [UIView] = []
        Self.collectTabButtons(in: capsule, into: &buttons)
        let sorted = buttons
            .map { (view: $0, rect: $0.convert($0.bounds, to: capsule)) }
            .sorted { $0.rect.minX < $1.rect.minX }
        guard !sorted.isEmpty else { pill.isHidden = true; return }
        var index = sorted.firstIndex { ($0.view as? UIControl)?.isSelected == true }
        if index == nil, let bar = targetBar, let item = bar.selectedItem,
           let idx = bar.items?.firstIndex(of: item), idx < sorted.count {
            index = idx
        }
        guard let selected = index else { pill.isHidden = true; return }
        let btn = sorted[selected].rect
        let height = glassFrame.height - 10
        var target = CGRect(
            x: btn.minX - 3,
            y: glassFrame.minY + 5,
            width: btn.width + 6,
            height: height
        )
        target.origin.x = max(glassFrame.minX + 3, min(target.origin.x, glassFrame.maxX - target.width - 3))
        pill.layer.cornerRadius = height / 2
        if pill.isHidden {
            pill.frame = target
            pill.isHidden = false
            pillIndex = selected
        } else if pillIndex != selected {
            pillIndex = selected
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.beginFromCurrentState]) {
                pill.frame = target
            }
        } else if abs(pill.frame.minX - target.minX) > 0.5 || abs(pill.frame.width - target.width) > 0.5 {
            pill.frame = target
        }
        diag.glassSummary = "已装+选中\(selected)"
    }

    private static func subtreeContainsTabButton(_ view: UIView) -> Bool {
        if shortClassName(of: view) == "UITabBarButton" { return true }
        return view.subviews.contains { subtreeContainsTabButton($0) }
    }

    private static func collectTabButtons(in view: UIView, into result: inout [UIView]) {
        for sub in view.subviews {
            if shortClassName(of: sub) == "UITabBarButton" {
                result.append(sub)
            } else {
                collectTabButtons(in: sub, into: &result)
            }
        }
    }

    private func collectCandidates(
        from view: UIView,
        window: UIWindow,
        classicTabBar: UITabBar,
        depth: Int,
        into result: inout [(view: UIView, frame: CGRect, titles: Int, depth: Int)]
    ) {
        for subview in view.subviews {
            guard subview !== classicTabBar,
                  !subview.isDescendant(of: classicTabBar),
                  !(subview is UIScrollView),
                  !Self.isCell(subview) else { continue }
            let subviewDepth = depth + 1
            if subviewDepth <= Self.maxDepth,
               !subview.isHidden, subview.alpha > 0.01,
               let frame = restingFrame(of: subview, in: window),
               qualifies(frame, in: window),
               identityCheck(subview, in: window, classicTabBar: classicTabBar) {
                result.append((subview, frame, matchedTabTitles(in: subview).count, subviewDepth))
            }
            collectCandidates(from: subview, window: window, classicTabBar: classicTabBar, depth: subviewDepth, into: &result)
        }
    }

    // MARK: Identity (ios18.8)

    /// The identity rules, applied identically to fresh candidates
    /// and to the cached target on every tick: not the classic bar
    /// or anything inside it, not a cell, not inside a scroll view,
    /// shallow in the window hierarchy, and carrying at least three
    /// of the root tab titles in its subtree.
    private func identityCheck(_ view: UIView, in window: UIWindow, classicTabBar: UITabBar) -> Bool {
        guard view !== classicTabBar, !view.isDescendant(of: classicTabBar) else { return false }
        guard !Self.isCell(view) else { return false }
        guard !Self.isInsideScrollView(view) else { return false }
        guard let depth = Self.depth(of: view, in: window), depth <= Self.maxDepth else { return false }
        guard matchedTabTitles(in: view).count >= 3 else { return false }
        return true
    }

    /// Table/collection cells and any subclass — by type, and by
    /// class name as a belt over private subclasses (SwiftUI's
    /// ListCollectionViewCell is a UICollectionViewCell subclass,
    /// but the name check keeps the exclusion honest even where the
    /// type check's class cluster surprises).
    private static func isCell(_ view: UIView) -> Bool {
        if view is UITableViewCell || view is UICollectionViewCell { return true }
        let name = NSStringFromClass(type(of: view))
        return name.contains("CollectionViewCell") || name.contains("TableViewCell")
    }

    /// Whether the view sits anywhere inside a scroll view's
    /// subtree (itself included): content territory, where the
    /// floating chrome can never live.
    private static func isInsideScrollView(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let node = current {
            if node is UIScrollView { return true }
            current = node.superview
        }
        return false
    }

    /// Number of superview hops from the view up to the window, or
    /// nil when the view is not in that window's hierarchy at all.
    private static func depth(of view: UIView, in window: UIWindow) -> Int? {
        var depth = 0
        var current: UIView? = view
        while let node = current {
            if node === window { return depth }
            depth += 1
            current = node.superview
        }
        return nil
    }

    /// The distinct root tab titles found in the view's subtree, as
    /// label text or accessibility labels. An exact
    /// match counts; so does a title followed by a short suffix, as
    /// accessibility labels may carry one ("首页" plus a state tail).
    private func matchedTabTitles(in view: UIView) -> Set<String> {
        var texts: Set<String> = []
        collectTexts(in: view, into: &texts)
        return Self.tabTitles.filter { title in
            texts.contains { text in
                text == title || (text.hasPrefix(title) && text.count - title.count <= 6)
            }
        }
    }

    private func collectTexts(in view: UIView, into texts: inout Set<String>) {
        func add(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { texts.insert(trimmed) }
        }
        if let label = view as? UILabel { add(label.text) }
        // (No UIButton.title(for:) read: in this SDK that getter is
        // main-actor isolated and this locator is deliberately
        // nonisolated; a button's accessibility label mirrors its
        // title, so the identity check loses nothing.)
        add(view.accessibilityLabel)
        for subview in view.subviews {
            collectTexts(in: subview, into: &texts)
        }
    }

    private static func shortClassName(of view: UIView) -> String {
        let full = NSStringFromClass(type(of: view))
        let short = full.split(separator: ".").last.map(String.init) ?? full
        return String(short.prefix(24))
    }
}

// MARK: - Tab bar minimize behavior (real iOS 18 implementation)
//
// iOS 26's `.tabBarMinimizeBehavior(.onScrollDown)` slides the tab bar
// away while the user scrolls down and brings it back on scroll up. The
// machinery below reproduces that on iOS 18 for this app's root TabView,
// which is a native UITabBarController with a bottom UITabBar.
//
// Why this is a rewrite, not a patch: the first implementation observed
// exactly ONE scroll view, picked by a heuristic scan (content size,
// window intersection, largest visible area), and hid/showed the bar
// with one-shot animations once an accumulated same-direction delta
// crossed a threshold. On a real device it never fired at all — the bar
// did not move a single point during seconds of continuous scrolling.
// The design had no recovery path: inside the home tab's paging
// container several scroll views coexist, so a wrong or empty pick left
// the engine permanently latched onto a view whose offset never
// changes (or onto nothing), and every retarget reset the accumulator.
// This version removes picking from the critical path:
//
//   * The engine tracks EVERY plausible vertical scroll view in the
//     visible tab's hierarchy (the set is rescanned by a 4 Hz
//     housekeeping tick; views that leave the hierarchy are dropped
//     within one tick). Whichever view's contentOffset actually
//     changes drives the bar, so there is no "wrong view" failure
//     mode. A CADisplayLink polls the tracked offsets every frame as
//     the primary driver (see the ios18.6 note below); string-based
//     KVO on the same views feeds the same handler as an auxiliary
//     signal, but nothing depends on it firing.
//   * The bar follows the finger: each offset delta moves the bar by
//     the same amount, clamped to [0, travel distance], applied to
//     the bar's transform with no animation. When scrolling comes
//     to rest mid-way, the bar snaps to fully shown or fully hidden.
//   * (ios18.6 and earlier also shrank the selected tab's bottom
//     additionalSafeAreaInsets in proportion to the translation so
//     content reclaimed the classic bar's strip; ios18.7 removed
//     that linkage — see its note below.)
//   * Switching tabs, pushing or popping resets to the shown state.
//     When SwiftUI hides the bar itself (the chat page) the engine
//     clears its footprint and stays out of the way. Only a bottom bar
//     is managed; the iPad sidebar/top bar is left alone.
//
// The same engine also gives the tab bar its glass background: on
// iOS 18 the bar otherwise renders with no material at all — icons
// floating directly over scrolling content — because neither the app
// nor SwiftUI's default supplies a scroll-edge appearance for it.
// See `applyGlassAppearanceIfNeeded`.
//
// ios18.6 changes (the build above never moved the bar on a real
// device — clicks worked, the glass worked, the bar simply never
// translated): the drive path no longer depends on KVO at all. A
// CADisplayLink registered in the run loop's .common modes — so it
// keeps firing while the run loop is in tracking mode mid-scroll —
// polls the tracked scroll views' current contentOffset every frame
// and feeds any drift through the same delta handler; KVO remains
// only as an auxiliary signal. The display link also re-asserts the
// bar's transform from the current translation every frame (outside
// a snap animation), so a system layout pass that clears the
// transform cannot silently undo the bar's position. Tab switches
// still reset immediately, but a change of the navigation stack's
// top view controller must survive two consecutive housekeeping
// ticks before it resets the bar — a SwiftUI hosting controller can
// be swapped without any navigation happening, and resetting on
// every swap pins the bar to shown forever. Finally, the engine
// publishes its vital signs to `LegacyTabBarDiagnostics`, shown in
// Settings, so a silent failure names its own dead stage.
//
// ios18.7 changes (the ios18.6 build's diagnostics came back from a
// real device with every number healthy — polling live, offsetY
// climbing, computed translation at 71.7 of ~83 — while the user
// confirmed the visible bar never moved): the drive chain was fine
// and the OUTPUT was aimed at the wrong object. The classic
// `UITabBar` is 83pt tall and flush with the window's edges; the
// bar on screen is a ~70pt floating capsule inset ~8pt from the
// sides with a ~12pt gap below it — SwiftUI's own `.sidebarAdaptable`
// chrome, not the classic bar and not any view in the app's sources.
// The engine therefore no longer transforms the classic bar at all
// (and no longer mutates `additionalSafeAreaInsets` — that linkage
// existed to let content reclaim the classic bar's strip; the
// floating capsule overlays content, so there is no strip to
// reclaim, and the constant inset churn only bought layout passes).
// Its translation now goes to `LegacyTabBarTranslationStore`, and
// `LegacyTabBarCapsuleApplier` applies it to the real capsule,
// located by geometry in the window hierarchy. Scroll discovery,
// the state machine, the snap, and the glass background are
// unchanged from ios18.6.
//
// ios18.8 changes (the ios18.7 build's diagnostics came back with
// 当前位移 and 应用位移 agreeing at 59.3 while the visible bar sat
// still — 目标 named a ListCollectionViewCell): geometry alone
// nominates impostors, so the applier's locator now proves identity
// before it grabs anything. Cells and anything inside a scroll view
// subtree are hard-excluded, a candidate's subtree must carry at
// least three of the root tab titles, the cached target is fully
// revalidated every tick (including a motion probe: a target whose
// resting origin travels with the scrolling content is content, not
// chrome, and is restored and dropped), and when nothing passes
// every rule the locator holds nothing and reports 未找到 instead
// of settling for a geometric lookalike. The drive chain, the
// shared store, and the state machine are unchanged from ios18.7.
//
// ios18.9 changes (the ios18.8 build's diagnostics came back with
// 目标 未找到, 底部栏 否 and zero tracked scroll views): the
// identity gate rejected the real capsule as well — SwiftUI's
// chrome does not expose its titles as label text or view
// accessibility labels in the view subtree — and eligibility was
// bound to locate success, so the one miss shut the whole engine
// down: no scroll views were even tracked. Two changes follow.
// Eligibility is decoupled: `bottomBarEligible` is now only the
// diagnostics' "capsule currently held" state, and the scroll
// rescan, the frame drive loop and the offset handler no longer
// gate on it — the engine always drives its state machine and
// writes the shared store, and the translation simply waits there
// until the applier adopts a target. And the applier's primary
// locator is now hit-test probing, with the ios18.8 identity scan
// as its fallback (see the applier's ios18.9 note). The state
// machine, the snap, and the follow-the-finger driving are
// unchanged.
//
// ios18.18 changes (the user compared on the feed detail page,
// scrolled into the comments: upstream's bar is gone, ours never
// sank — while the root pages were never reported broken): the
// drive chain and scroll discovery are page-independent and check
// out for the detail page (its List's collection view is tracked
// and polled exactly like the home pager's scroll views). The
// page-dependent stage is the believed-top-change reset: a pushed
// destination's hosting controller can be rebuilt under the same
// page (content settling, staged comment loads) and every believed
// rebuild reset the translation to shown, faster than scrolling
// could rebuild it. The reset now requires evidence of a genuine
// navigation — the stack depth changed, or the new top is at its
// top (see the note in `tick`). Companion change in the applier:
// a bar-route target that IS the controller's own tab bar is
// revalidated by identity instead of hit-test re-probing.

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

    // MARK: Scroll observation

    /// One observed scroll view. Observation uses classic string-based
    /// KVO: in the current SDK `contentOffset` is main-actor isolated
    /// (even forming the key path outside a main-actor context is an
    /// error) and the block-based KVO handler is `@Sendable` (capturing
    /// the engine in it is a data-race error), so the string form is
    /// the only route that compiles. Its dangling-registration risk is
    /// bounded by the tick: a scroll view that leaves the visible
    /// hierarchy is unregistered within one tick, well before SwiftUI
    /// would deallocate it.
    private final class ScrollTracker {
        weak var scrollView: UIScrollView?
        var isObserving = false
        var lastOffsetY: CGFloat

        init(scrollView: UIScrollView) {
            self.scrollView = scrollView
            self.lastOffsetY = scrollView.contentOffset.y
        }
    }

    /// KVO context token: only its address is ever used, the value is
    /// never mutated, hence the explicit concurrency opt-out.
    private nonisolated(unsafe) static var kvoContext = 0

    private var trackers: [ObjectIdentifier: ScrollTracker] = [:]

    // MARK: Bar state

    /// Current bar translation: 0 = fully shown,
    /// `capsuleApplier.travelDistance` = fully hidden below the
    /// screen edge. Mirrored into `LegacyTabBarTranslationStore` at
    /// every choke point (applyTranslation / animateTranslation /
    /// resetBarState); the applier owns the visible bar's transform.
    private var translation: CGFloat = 0
    private var isSnapping = false

    /// ios18.7: applies the translation to the visible floating
    /// capsule (see the applier's documentation). The classic
    /// `UITabBar` is no longer transformed, and the former
    /// `additionalSafeAreaInsets` linkage is gone with it.
    private let capsuleApplier = LegacyTabBarCapsuleApplier()

    /// How far the bar must travel to hide completely: the
    /// capsule's own travel distance once it is located, falling
    /// back to the classic bar's height before that. Since ios18.9
    /// the engine drives whether or not a capsule is currently
    /// held — the translation waits in the shared store and the
    /// applier applies it the moment a target is adopted — so the
    /// fallback only sizes the state machine until then.
    private var currentTravelDistance: CGFloat {
        capsuleApplier.travelDistance > 0
            ? capsuleApplier.travelDistance
            : (tabBarController?.tabBar.bounds.height ?? 0)
    }

    // MARK: Housekeeping state

    private var tickTimer: Timer?
    /// Frame-rate drive loop; see `driveTick`. Registered in the run
    /// loop's .common modes so it keeps firing during scroll tracking.
    private var displayLink: CADisplayLink?
    private var snapTimer: Timer?
    /// How many times the snap has been deferred because a tracked
    /// scroll view still claims to be moving. Capped so the bar always
    /// converges to fully shown or fully hidden at rest, even if a
    /// scroll view's dragging/decelerating flags get stuck on.
    private var snapDeferCount = 0
    private weak var lastSelectedViewController: UIViewController?
    private weak var lastTopViewController: UIViewController?
    /// A not-yet-believed change of the stack's top view controller:
    /// it must be seen on two consecutive ticks before it resets the
    /// bar (see the note in `tick`).
    private weak var pendingTopViewController: UIViewController?
    private var topChangeStreak = 0
    /// Navigation stack depth at the last believed top (ios18.18):
    /// a genuine push/pop changes it, a SwiftUI hosting-controller
    /// rebuild of the same page does not — the distinction the
    /// believed-top-change branch in `tick` now resets on.
    private var lastNavDepth = 0
    private var bottomBarEligible = false
    private var barHiddenBySwiftUI = false

    // MARK: Tab bar glass background state

    private var glassAppearance: UITabBarAppearance?
    private var originalStandardAppearance: UITabBarAppearance?
    private var originalScrollEdgeAppearance: UITabBarAppearance?
    private var didCaptureOriginalAppearances = false
    private var appearanceMisses = 0
    private weak var glassBackdropView: LegacyGlassBackdropUIView?
    private var usesGlassBackdropView = false

    private static let tickInterval: TimeInterval = 0.25
    private static let snapDelay: TimeInterval = 0.15
    private static let snapDuration: TimeInterval = 0.2

    init(behavior: LegacyTabBarMinimizeBehavior) {
        self.behavior = behavior
        super.init()
    }

    deinit {
        tickTimer?.invalidate()
        displayLink?.invalidate()
        snapTimer?.invalidate()
        for tracker in trackers.values where tracker.isObserving {
            tracker.scrollView?.removeObserver(self, forKeyPath: "contentOffset", context: &Self.kvoContext)
        }
    }

    func attach(anchor: UIView) {
        anchorView = anchor
        LegacyTabBarDiagnostics.shared.engineAttached = true
        if tickTimer == nil {
            let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
                self?.tick()
            }
            RunLoop.main.add(timer, forMode: .common)
            tickTimer = timer
        }
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(driveTick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        capsuleApplier.start()
        tick()
    }

    func detach() {
        LegacyTabBarDiagnostics.shared.engineAttached = false
        tickTimer?.invalidate()
        tickTimer = nil
        displayLink?.invalidate()
        displayLink = nil
        snapTimer?.invalidate()
        snapTimer = nil
        removeAllTrackers()
        resetBarState()
        capsuleApplier.stop()
        restoreGlassAppearance()
        tabBarController = nil
        anchorView = nil
    }

    // MARK: Tab bar controller resolution

    private func resolveTabBarController() -> UITabBarController? {
        if let tabBarController {
            // Drop a stale cache: a controller whose view has left the
            // window while the anchor lives in one belongs to a
            // hierarchy that is gone; keeping it would gate every
            // later stage on a dead object.
            if tabBarController.viewIfLoaded?.window != nil || anchorView?.window == nil {
                return tabBarController
            }
            self.tabBarController = nil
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
        // Last resort: search every window in the anchor's scene, not
        // just the anchor's own window (the root tab hierarchy can
        // live in a sibling window during scene setup).
        if let scene = anchorView.window?.windowScene {
            for window in scene.windows {
                if let root = window.rootViewController,
                   let controller = findTabBarController(in: root) {
                    tabBarController = controller
                    return controller
                }
            }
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

    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController {
            return navigation
        }
        for child in controller.children {
            if let found = findNavigationController(in: child) {
                return found
            }
        }
        return nil
    }

    // MARK: Periodic housekeeping

    private func tick() {
        let diag = LegacyTabBarDiagnostics.shared
        diag.tickCount += 1
        guard let controller = resolveTabBarController() else {
            diag.tabBarControllerFound = false
            return
        }
        diag.tabBarControllerFound = true
        applyGlassAppearanceIfNeeded(controller)
        let tabBar = controller.tabBar
        let window = controller.view.window

        // SwiftUI hid the bar itself (e.g. the chat page): either via
        // isHidden, or by parking it below the window edge at a moment
        // when we are not the ones translating it. Clear our footprint
        // and stay out of the way until it comes back.
        let parkedOffscreen = translation == 0
            && window != nil
            && tabBar.frame.minY >= (window?.bounds.height ?? .infinity) - 1
        if tabBar.isHidden || parkedOffscreen {
            barHiddenBySwiftUI = true
            if translation != 0 {
                resetBarState()
            }
            removeAllTrackers()
            return
        }
        barHiddenBySwiftUI = false

        // Safety net for the "dead tab bar" regression: whenever the
        // bar is meant to be fully shown, its interaction must be on.
        // The engine no longer turns it off anywhere (see
        // applyTranslation), so this only repairs state left behind by
        // anything else.
        if translation == 0 && !tabBar.isUserInteractionEnabled {
            tabBar.isUserInteractionEnabled = true
        }

        updateEligibility(controller)
        diag.bottomBarEligible = bottomBarEligible

        let selected = controller.selectedViewController
        let navContext = navigationContext(for: selected)
        let top = navContext.top
        if selected !== lastSelectedViewController {
            // Tab switch: the identity is reliable, reset at once.
            lastSelectedViewController = selected
            lastTopViewController = top
            lastNavDepth = navContext.depth
            pendingTopViewController = nil
            topChangeStreak = 0
            resetBarState()
            rescanScrollViews(controller)
            diag.trackedScrollViewCount = trackers.count
            return
        }
        if top !== lastTopViewController {
            // A push/pop changes the stack's top and must reset the
            // bar — but a SwiftUI hosting controller can also be
            // swapped with no navigation happening at all, and
            // resetting on every swap pins the bar to shown forever
            // (one of the ways the previous build could never move).
            // Believe the change only once the same new top survives
            // two consecutive ticks; until then fall through and keep
            // driving with the freshly rescanned trackers.
            if top === pendingTopViewController {
                topChangeStreak += 1
            } else {
                pendingTopViewController = top
                topChangeStreak = 1
            }
            if topChangeStreak >= 2 {
                lastTopViewController = top
                pendingTopViewController = nil
                topChangeStreak = 0
                rescanScrollViews(controller)
                diag.trackedScrollViewCount = trackers.count
                // ios18.18: a believed top change is not always a
                // navigation. A pushed destination's hosting
                // controller can be rebuilt under the same page —
                // the feed detail page settling its content, staged
                // comment loads — with the stack depth and the
                // scroll position unchanged, and resetting on every
                // rebuild zeroed the translation faster than
                // scrolling could rebuild it: on the detail page
                // the bar never sank (the root pages, whose hosting
                // controllers are never rebuilt, were unaffected).
                // Reset only when the stack depth really changed
                // (a genuine push/pop) or when the new top is
                // actually at its top; a rebuilt page that is
                // already scrolled deep keeps the bar state its
                // scroll position dictates.
                let depthChanged = navContext.depth != lastNavDepth
                lastNavDepth = navContext.depth
                let anyScrolledDeep = trackers.values.contains { tracker in
                    guard let scrollView = tracker.scrollView else { return false }
                    return scrollView.contentOffset.y
                        > -scrollView.adjustedContentInset.top + 24
                }
                if depthChanged || !anyScrolledDeep {
                    resetBarState()
                }
                return
            }
        } else {
            pendingTopViewController = nil
            topChangeStreak = 0
        }

        rescanScrollViews(controller)
        diag.trackedScrollViewCount = trackers.count
        pollTrackedOffsets()
        syncGlassBackdropFrame(controller)
        diag.translation = translation

        // Rotation while partially translated: re-apply so the
        // translation clamps to the bar's new height.
        if translation > 0 {
            applyTranslation(translation)
        }
    }

    private func updateEligibility(_ controller: UITabBarController) {
        // ios18.7: eligibility is about the VISIBLE bar — a floating
        // capsule at the bottom of the window, located by the
        // applier. A top bar or sidebar (iPad) produces no such
        // capsule and never qualifies. The applier derives its
        // geometry from the capsule's untransformed resting frame,
        // so unlike the classic-bar check this stays valid at any
        // translation.
        // ios18.9: the result is now ONLY the diagnostics' "capsule
        // currently held" state — nothing gates on it any more, the
        // ios18.8 coupling having proved fatal (one locate miss
        // stopped scroll tracking and driving altogether). The call
        // itself still matters: it is the engine's per-tick chance
        // to (re)locate and revalidate the capsule.
        bottomBarEligible = capsuleApplier.locate(
            in: controller.view.window,
            classicTabBar: controller.tabBar
        )
    }

    /// The selected tab's navigation context: the stack's top view
    /// controller (the identity the reset logic watches) and the
    /// stack's depth (the ios18.18 witness that separates a genuine
    /// push/pop from a hosting-controller rebuild of the same page).
    private func navigationContext(for selected: UIViewController?) -> (top: UIViewController?, depth: Int) {
        guard let selected else { return (nil, 0) }
        if let navigation = findNavigationController(in: selected) {
            return (navigation.topViewController ?? navigation, navigation.viewControllers.count)
        }
        return (selected, 0)
    }

    // MARK: Scroll view discovery (observe all, drive from any)

    private func rescanScrollViews(_ controller: UITabBarController) {
        // ios18.9: no eligibility gate — scroll views are tracked
        // whether or not a capsule is currently held, so the drive
        // chain is live the moment a target is adopted.
        guard let selected = controller.selectedViewController,
              let rootView = selected.viewIfLoaded,
              rootView.window != nil else {
            removeAllTrackers()
            return
        }
        var all: [UIScrollView] = []
        collectScrollViews(from: rootView, into: &all)
        let candidates = all.filter(isTrackableCandidate)
        let candidateIDs = Set(candidates.map { ObjectIdentifier($0) })

        let staleIDs = trackers.keys.filter { !candidateIDs.contains($0) }
        for id in staleIDs {
            if let tracker = trackers[id] {
                stopTracking(tracker)
            }
            trackers[id] = nil
        }
        for scrollView in candidates {
            let id = ObjectIdentifier(scrollView)
            guard trackers[id] == nil else { continue }
            let tracker = ScrollTracker(scrollView: scrollView)
            trackers[id] = tracker
            startTracking(tracker, scrollView: scrollView)
        }
    }

    private func startTracking(_ tracker: ScrollTracker, scrollView: UIScrollView) {
        guard !tracker.isObserving else { return }
        scrollView.addObserver(self, forKeyPath: "contentOffset", options: [], context: &Self.kvoContext)
        tracker.isObserving = true
    }

    private func stopTracking(_ tracker: ScrollTracker) {
        guard tracker.isObserving else { return }
        tracker.isObserving = false
        tracker.scrollView?.removeObserver(self, forKeyPath: "contentOffset", context: &Self.kvoContext)
    }

    override func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard context == &Self.kvoContext,
              keyPath == "contentOffset",
              let scrollView = object as? UIScrollView,
              let tracker = trackers[ObjectIdentifier(scrollView)],
              tracker.scrollView === scrollView else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        handleOffsetChange(of: scrollView, tracker: tracker)
    }

    private func isTrackableCandidate(_ scrollView: UIScrollView) -> Bool {
        guard !scrollView.isHidden, scrollView.alpha > 0.01, scrollView.window != nil else { return false }
        guard scrollView.bounds.height >= 100 else { return false }
        // Vertical scrolling potential only. This skips the horizontal
        // pager and the chip strips, whose content never grows taller
        // than their bounds; their contentOffset.y cannot change
        // anyway, so observing them would be pure noise.
        return scrollView.contentSize.height > scrollView.bounds.height + 1
            || scrollView.alwaysBounceVertical
    }

    private func collectScrollViews(from view: UIView, into result: inout [UIScrollView]) {
        if let scrollView = view as? UIScrollView {
            result.append(scrollView)
        }
        for subview in view.subviews {
            collectScrollViews(from: subview, into: &result)
        }
    }

    private func removeAllTrackers() {
        for tracker in trackers.values { stopTracking(tracker) }
        trackers.removeAll()
    }

    /// Polling driver: read every tracked view's current offset and
    /// feed any drift through the delta handler. Used by both the
    /// housekeeping tick and the frame drive loop below, so an offset
    /// change is picked up whether or not KVO ever fires for it.
    private func pollTrackedOffsets() {
        for tracker in trackers.values {
            guard let scrollView = tracker.scrollView else { continue }
            if scrollView.contentOffset.y != tracker.lastOffsetY {
                handleOffsetChange(of: scrollView, tracker: tracker)
            }
        }
    }

    /// Frame-rate drive loop (ios18.6): the engine's PRIMARY driver.
    /// The previous builds put the critical path on KVO notifications
    /// for `contentOffset`, with this poll as a 4 Hz fallback behind
    /// two gates in `tick()`; on a real device the bar never moved,
    /// and a SwiftUI-bridged scroll view moving its offset without a
    /// KVO notification is enough to explain that on its own. The
    /// display link is registered in the run loop's .common modes, so
    /// unlike a .default-mode timer it keeps firing while the run
    /// loop is in tracking mode during a scroll. Every frame it polls
    /// the tracked offsets directly and re-asserts the bar's
    /// transform from the current translation, so neither a silent
    /// scroll view nor a layout pass that clears the transform can
    /// leave the bar stuck at shown.
    @objc private func driveTick() {
        let diag = LegacyTabBarDiagnostics.shared
        diag.driveTickCount += 1
        guard let controller = tabBarController,
              !barHiddenBySwiftUI,
              !controller.tabBar.isHidden else { return }
        pollTrackedOffsets()
        // Re-assert the capsule's transform — but not during a snap:
        // the snap animation owns the transform until it completes
        // (its model value is already the target translation, so
        // re-asserting would jump the bar straight to the end state).
        if !isSnapping {
            capsuleApplier.reassert()
        }
        diag.translation = translation
        diag.appliedTranslation = LegacyTabBarTranslationStore.shared.appliedTranslation
    }

    // MARK: Follow-the-finger driving

    private func handleOffsetChange(of scrollView: UIScrollView, tracker: ScrollTracker) {
        let newY = scrollView.contentOffset.y
        let previousY = tracker.lastOffsetY
        tracker.lastOffsetY = newY
        LegacyTabBarDiagnostics.shared.lastOffsetY = newY

        guard let controller = tabBarController,
              !barHiddenBySwiftUI,
              !controller.tabBar.isHidden else { return }

        if isSnapping {
            // A fresh touch during the snap hands control back to the
            // finger; passive deceleration during the snap is ignored.
            if scrollView.isTracking {
                isSnapping = false
                snapTimer?.invalidate()
                snapTimer = nil
                capsuleApplier.cancelAnimations()
            } else {
                return
            }
        }

        let topY = -scrollView.adjustedContentInset.top
        if newY <= topY + 0.5 {
            // At (or rubber-banded above) the top: the bar must show.
            if translation != 0 {
                applyTranslation(0)
            }
            cancelPendingSnap()
            return
        }

        // Ignore rubber-band overshoot at both ends: only movement
        // inside the real scrollable range drives the bar, so bouncing
        // at the bottom does not pump the bar in and out.
        let maxY = max(
            topY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let effectiveDy = min(max(newY, topY), maxY) - min(max(previousY, topY), maxY)
        guard effectiveDy != 0 else { return }
        LegacyTabBarDiagnostics.shared.lastDy = effectiveDy

        switch behavior {
        case .onScrollDown, .automatic:
            applyTranslation(translation + effectiveDy)
        case .onScrollUp:
            applyTranslation(translation - effectiveDy)
        case .never:
            return
        }
        // Real finger-driven movement restarts the snap deferral
        // budget; only the snap's own re-checks consume it.
        snapDeferCount = 0
        scheduleSnap()
    }

    private func applyTranslation(_ newValue: CGFloat) {
        let maxTranslation = currentTravelDistance
        let clamped = min(max(newValue, 0), maxTranslation)
        translation = clamped
        LegacyTabBarDiagnostics.shared.translation = clamped
        // The one and only output (ios18.7): publish to the shared
        // store; the applier sets the visible capsule's transform
        // synchronously, so the bar follows the finger 1:1 with no
        // animation. The classic tab bar is not transformed and no
        // safe-area inset is mutated — see the ios18.7 note above.
        LegacyTabBarTranslationStore.shared.translation = clamped
        // The bar's user interaction is deliberately NEVER toggled by
        // the engine. Hit testing honours the transform: a bar slid
        // fully below the screen edge has no on-screen hit area, and a
        // partially shown bar stays tappable where it is visible. An
        // earlier build disabled interaction from a formula on every
        // offset change; any desync between that flag and the bar's
        // actual visibility leaves the whole bar dead to taps while
        // it sits on screen — the "tab bar does not respond"
        // regression reported on device. resetBarState() and the tick
        // assert the classic bar's flag ON as a safety net instead.
    }

    private func resetBarState() {
        let diag = LegacyTabBarDiagnostics.shared
        diag.resetCount += 1
        diag.translation = 0
        cancelPendingSnap()
        isSnapping = false
        translation = 0
        LegacyTabBarTranslationStore.shared.translation = 0
        capsuleApplier.cancelAnimations()
        if let tabBar = tabBarController?.tabBar {
            tabBar.isUserInteractionEnabled = true
        }
    }

    // MARK: Snap to shown / hidden once scrolling rests

    private func scheduleSnap() {
        cancelPendingSnap()
        let timer = Timer(timeInterval: Self.snapDelay, repeats: false) { [weak self] _ in
            self?.snapIfNeeded()
        }
        RunLoop.main.add(timer, forMode: .common)
        snapTimer = timer
    }

    private func cancelPendingSnap() {
        snapTimer?.invalidate()
        snapTimer = nil
    }

    private func snapIfNeeded() {
        guard tabBarController != nil, !barHiddenBySwiftUI else { return }
        let maxTranslation = currentTravelDistance
        guard translation > 0, translation < maxTranslation else { return }

        // Still moving? Check again after another quiet interval —
        // but only a bounded number of times. A tracked scroll view
        // whose movement flags never clear (it happens with SwiftUI
        // lists) must not leave the bar parked at a mid-way
        // translation forever, half sunk with its buttons half
        // off their visible area.
        let anyScrolling = trackers.values.contains { tracker in
            guard let scrollView = tracker.scrollView else { return false }
            return scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking
        }
        if anyScrolling && snapDeferCount < 8 {
            snapDeferCount += 1
            scheduleSnap()
            return
        }
        snapDeferCount = 0

        let target = translation > maxTranslation / 2 ? maxTranslation : 0
        isSnapping = true
        animateTranslation(to: target)
        let timer = Timer(timeInterval: Self.snapDuration + 0.05, repeats: false) { [weak self] _ in
            self?.isSnapping = false
        }
        RunLoop.main.add(timer, forMode: .common)
        snapTimer = timer
    }

    private func animateTranslation(to target: CGFloat) {
        guard tabBarController != nil else { return }
        translation = target

        // Animate the shared store value (ios18.7): the applier
        // applies it to the capsule's transform synchronously from
        // the store's didSet, so setting it inside the animation
        // block animates the capsule with the same 0.2s ease-out as
        // before. The store is captured because the animation
        // closure is @Sendable in the current SDK and may only
        // capture values, not the engine.
        let store = LegacyTabBarTranslationStore.shared
        let apply: @Sendable () -> Void = {
            store.translation = target
        }
        UIView.animate(
            withDuration: Self.snapDuration,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
            animations: apply
        )
        // Interaction stays enabled through the snap as well; see the
        // note in applyTranslation. The transform alone decides what
        // part of the bar is on screen and therefore hittable.
    }

    // MARK: Tab bar glass background
    //
    // On iOS 18 the root tab bar renders with no background material at
    // all (the app never sets an appearance, and the system default
    // leaves the scroll-edge state transparent), so the tab icons float
    // directly over scrolling content. The primary fix is a
    // UITabBarAppearance with the LegacyGlass recipe — ultra-thin
    // material blur plus the same translucent fill values as
    // LegacyGlassBackdropUIView — assigned to both the standard and the
    // scroll-edge appearance, re-asserted by the tick if anything
    // replaces it. If something keeps overwriting the appearance, the
    // engine falls back to inserting a real LegacyGlassBackdropUIView
    // inside the tab bar, which nothing can overwrite.

    private func applyGlassAppearanceIfNeeded(_ controller: UITabBarController) {
        let tabBar = controller.tabBar
        if usesGlassBackdropView {
            if glassBackdropView == nil || glassBackdropView?.superview !== tabBar {
                installGlassBackdropView(controller)
            }
            syncGlassBackdropFrame(controller)
            return
        }
        if !didCaptureOriginalAppearances {
            originalStandardAppearance = tabBar.standardAppearance
            originalScrollEdgeAppearance = tabBar.scrollEdgeAppearance
            didCaptureOriginalAppearances = true
        }
        if glassAppearance == nil {
            let appearance = UITabBarAppearance()
            appearance.configureWithDefaultBackground()
            appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
            appearance.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 0.07, alpha: 0.45)
                    : UIColor(white: 1.0, alpha: 0.5)
            }
            glassAppearance = appearance
        }
        guard let appearance = glassAppearance else { return }
        if tabBar.standardAppearance === appearance && tabBar.scrollEdgeAppearance === appearance {
            appearanceMisses = 0
            return
        }
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        appearanceMisses += 1
        if appearanceMisses > 3 {
            installGlassBackdropView(controller)
        }
    }

    private func installGlassBackdropView(_ controller: UITabBarController) {
        usesGlassBackdropView = true
        let tabBar = controller.tabBar
        // Restore the system appearances; the backdrop view replaces
        // them as the bar's background.
        if didCaptureOriginalAppearances {
            tabBar.standardAppearance = originalStandardAppearance ?? tabBar.standardAppearance
            tabBar.scrollEdgeAppearance = originalScrollEdgeAppearance
        }
        if glassBackdropView == nil || glassBackdropView?.superview !== tabBar {
            glassBackdropView?.removeFromSuperview()
            let backdrop = LegacyGlassBackdropUIView()
            backdrop.isUserInteractionEnabled = false
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Above the bar's own background subview(s), below the tab
            // buttons (direct UIControl subviews of the tab bar). The
            // backdrop is a subview, so it follows the bar's transform
            // when the bar slides away.
            let buttonIndex = tabBar.subviews.firstIndex { $0 is UIControl } ?? tabBar.subviews.count
            tabBar.insertSubview(backdrop, at: buttonIndex)
            glassBackdropView = backdrop
        }
        syncGlassBackdropFrame(controller)
    }

    private func syncGlassBackdropFrame(_ controller: UITabBarController) {
        guard usesGlassBackdropView, let backdrop = glassBackdropView else { return }
        let tabBar = controller.tabBar
        let bounds = tabBar.bounds
        if backdrop.frame != bounds {
            backdrop.frame = bounds
        }
        // Keep the backdrop below the tab buttons. It is inserted
        // below the first UIControl subview, but if it was installed
        // before the buttons existed it landed on top of the subview
        // stack, and UIKit does not promise where later-added buttons
        // go. The backdrop's hitTest already returns nil, so this is
        // about visuals (buttons must render above the glass), not
        // touches — but keep the stack honest anyway.
        if let backdropIndex = tabBar.subviews.firstIndex(of: backdrop),
           let buttonIndex = tabBar.subviews.firstIndex(where: { $0 is UIControl }),
           backdropIndex > buttonIndex {
            backdrop.removeFromSuperview()
            tabBar.insertSubview(backdrop, at: buttonIndex)
        }
    }

    private func restoreGlassAppearance() {
        glassBackdropView?.removeFromSuperview()
        glassBackdropView = nil
        usesGlassBackdropView = false
        if didCaptureOriginalAppearances, let tabBar = tabBarController?.tabBar {
            if let originalStandardAppearance {
                tabBar.standardAppearance = originalStandardAppearance
            }
            tabBar.scrollEdgeAppearance = originalScrollEdgeAppearance
        }
        didCaptureOriginalAppearances = false
        glassAppearance = nil
        appearanceMisses = 0
    }
}

/// Opaque backing for the safeAreaBar shim. On iOS 26 the system
/// gives safe-area bars a glass/scroll-edge treatment, so upstream
/// leaves the bar content transparent and lets scrolled content
/// pass underneath. On iOS 18 that reads as clutter blocking the
/// feed (user report 2026-12-03: the home category strip "挡视野"),
/// so the shim pins the bar down with the page background colour —
/// same choice as C001PageBackgroundModifier — turning it into a
/// solid fixed header.
private struct LegacySafeAreaBarBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.oledPureBlack) private var oledPureBlack

    func body(content: Content) -> some View {
        let bg: Color = (colorScheme == .dark && oledPureBlack)
            ? .black
            : Color(.systemGroupedBackground)
        content.background(bg)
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
        safeAreaInset(edge: edge, alignment: alignment, spacing: spacing) {
            content()
                .frame(maxWidth: .infinity)
                .modifier(LegacySafeAreaBarBackgroundModifier())
        }
    }

    func tabBarMinimizeBehavior(_ behavior: LegacyTabBarMinimizeBehavior) -> some View {
        modifier(LegacyTabBarMinimizeModifier(behavior: behavior))
    }
}

// MARK: - tabViewBottomAccessory shim (iOS 26 -> iOS 18, v2.2.0)

/// Placement values for the bottom-accessory shim. iOS 18 has no
/// inline-in-the-tab-bar placement, so the shim always reports
/// `.expanded`: the accessory renders as its own bar floating
/// above the tab bar, which is the layout
/// `FeedDetailBottomAccessory`'s non-inline metrics describe.
public enum LegacyTabViewBottomAccessoryPlacement: Equatable, Sendable {
    case inline
    case expanded
}

private struct LegacyTabViewBottomAccessoryPlacementKey: EnvironmentKey {
    static let defaultValue: LegacyTabViewBottomAccessoryPlacement = .expanded
}

extension EnvironmentValues {
    public var tabViewBottomAccessoryPlacement: LegacyTabViewBottomAccessoryPlacement {
        get { self[LegacyTabViewBottomAccessoryPlacementKey.self] }
        set { self[LegacyTabViewBottomAccessoryPlacementKey.self] = newValue }
    }
}

extension View {
    /// iOS 18 stand-in for `View.tabViewBottomAccessory`: the
    /// accessory is overlaid at the bottom of the tab view, lifted
    /// clear of the floating tab bar capsule (~82pt of bar plus a
    /// gap), and backed by the legacy glass capsule so it reads as
    /// the same floating glass bar the system draws on iOS 26.
    func tabViewBottomAccessory<Accessory: View>(isEnabled: Bool, @ViewBuilder accessory: () -> Accessory) -> some View {
        overlay(alignment: .bottom) {
            if isEnabled {
                accessory()
                    .environment(\.tabViewBottomAccessoryPlacement, .expanded)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .legacyGlass(.regular, in: .capsule)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 92)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: isEnabled)
    }
}

// MARK: - ToolbarSpacer shim (iOS 26 -> iOS 18, v2.3.0)

/// iOS 18 stand-in for SwiftUI's iOS 26 `ToolbarSpacer`. `.fixed`
/// inserts a small fixed gap between toolbar items; `.flexible`
/// pushes neighbouring items apart. Implemented as a `ToolbarItem`
/// holding a fixed-width clear view / a `Spacer`, so the toolbar
/// layout reads the same on iOS 18. Declared in this module so it
/// shadows SwiftUI's iOS 26 type, same idea as the other shims in
/// this file; upstream call sites need no change.
public struct ToolbarSpacer: ToolbarContent {
    public enum Spacing {
        case fixed
        case flexible
    }

    private let spacing: Spacing
    private let placement: ToolbarItemPlacement

    public init(_ spacing: Spacing, placement: ToolbarItemPlacement) {
        self.spacing = spacing
        self.placement = placement
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: placement) {
            switch spacing {
            case .fixed:
                Color.clear.frame(width: 8, height: 1)
            case .flexible:
                Spacer()
            }
        }
    }
}
