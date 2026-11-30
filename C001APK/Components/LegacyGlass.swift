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
//   * tabBarMinimizeBehavior is a no-op: the iOS 18 tab bar simply stays
//     visible while scrolling.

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
        self
    }
}
