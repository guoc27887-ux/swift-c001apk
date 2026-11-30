import ObjectiveC
import QuartzCore
import SwiftUI
import UIKit

// MARK: - LegacyGlass: iOS 18 backport of the iOS 26 Liquid Glass chrome
//
// This file is part of the iOS 18 backport of Swift C001APK (S001).
// Original project © AsrielXuwu, licensed under AGPL-3.0; this backport
// keeps the same license and attribution.
//
// Telegram's iOS client solves the same problem with a `LegacyGlassView`:
// on systems without UIGlassEffect it captures the content behind a control
// with a private `CABackdropLayer`, blurs it with a private `CAFilter`
// gaussian blur, and warps it slightly with a private `CAMeshTransform` to
// fake the lens refraction of real Liquid Glass. This component mirrors that
// architecture:
//
//   * Backdrop sampling: `CABackdropLayer` (private QuartzCore class),
//     resolved at runtime via NSClassFromString. If the class is missing,
//     or its blur filter cannot be configured safely, the view falls back
//     to a public `UIVisualEffectView` with `.systemUltraThinMaterial`,
//     which is visually almost identical.
//   * Blur: `CAFilter` "gaussianBlur", created through the Objective-C
//     runtime. The filter's supported attributes are probed through its
//     `attributes` dictionary before any KVC write happens, so a missing
//     `inputRadius` key can never raise NSUnknownKeyException — the code
//     simply falls back to the UIVisualEffectView path instead.
//   * Refraction warp: `CAMeshTransform` (private QuartzCore class),
//     built through its runtime factory IMP and assigned to the backdrop
//     layer's private `meshTransform` property (probed with
//     `responds(to:)` first). A 4×4 grid keeps interior vertices identity
//     and pulls edge vertices slightly toward the center, which magnifies
//     the backdrop in the middle and compresses it at the rim — a subtle
//     lens feel. If any step is unavailable the warp is skipped entirely;
//     blur + tint + rim light still render. It is never a crash point.
//   * Rim light / specular: drawn in SwiftUI with a CAShapeLayer-equivalent
//     gradient stroke and a top-down white gradient wash, matching the
//     highlight behaviour of `.legacyGlass(.regular)`.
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
//   * The mesh warp is static, not touch-reactive like the iOS 26 lens.

// MARK: - Style value (mirrors the used subset of SwiftUI.GlassEffect)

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

// MARK: - Backdrop host view (CABackdropLayer with UIVisualEffectView fallback)

public final class LegacyGlassBackdropUIView: UIView {
    /// True when the private CABackdropLayer path is live; false when the
    /// public UIVisualEffectView fallback is in use.
    public private(set) var usesBackdropLayer = false
    private var fallbackBlurView: UIVisualEffectView?

    public override class var layerClass: AnyClass {
        // Resolve the private backdrop layer class at runtime; fall back to
        // a plain CALayer (plus a UIVisualEffectView subview) when absent.
        if let backdropClass = NSClassFromString("CABackdropLayer") {
            return backdropClass
        }
        return CALayer.self
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configureBackdrop()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureBackdrop()
    }

    private func configureBackdrop() {
        backgroundColor = .clear
        isOpaque = false

        let isBackdropLayer: Bool = {
            guard let backdropClass = NSClassFromString("CABackdropLayer") else { return false }
            return layer.isKind(of: backdropClass)
        }()

        if isBackdropLayer, let blurFilter = Self.makeGaussianBlurFilter(radius: 20) {
            layer.filters = [blurFilter]
            usesBackdropLayer = true
            // Best-effort lens warp; silently skipped when unavailable.
            Self.applyLensWarp(to: layer)
            return
        }

        // Public fallback: system ultra-thin material blur. If the layer is
        // a raw (unfiltered) CABackdropLayer it simply sits underneath and
        // the effect view blurs everything below it, including that layer.
        let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blurView.frame = bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.isUserInteractionEnabled = false
        addSubview(blurView)
        fallbackBlurView = blurView
    }

    // MARK: CAFilter gaussian blur (private API, runtime-probed)

    @MainActor
    private static func makeGaussianBlurFilter(radius: Double) -> NSObject? {
        guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else {
            return nil
        }
        let createSelector = NSSelectorFromString("filterWithName:")
        guard filterClass.responds(to: createSelector),
              let filter = filterClass.perform(createSelector, with: "gaussianBlur")?
                  .takeUnretainedValue() as? NSObject
        else {
            return nil
        }

        // Probe the filter's attribute table before writing through KVC:
        // setting an unsupported key on CAFilter would raise, so when the
        // probe cannot confirm `inputRadius` we bail out to the fallback.
        let attributesSelector = NSSelectorFromString("attributes")
        guard filter.responds(to: attributesSelector),
              let attributes = filter.perform(attributesSelector)?
                  .takeUnretainedValue() as? NSDictionary,
              attributes.object(forKey: "inputRadius") != nil
        else {
            return nil
        }
        filter.setValue(NSNumber(value: radius), forKey: "inputRadius")
        if attributes.object(forKey: "inputNormalizeEdges") != nil {
            // Avoid darkened rims where the blur kernel runs off the edge.
            filter.setValue(NSNumber(value: true), forKey: "inputNormalizeEdges")
        }
        return filter
    }

    // MARK: CAMeshTransform lens warp (private API, runtime-probed)

    /// Layout mirrors the private QuartzCore structs (see Bartosz
    /// Ciechanowski's CAMeshTransform reverse-engineering notes):
    /// CAMeshVertex { CGPoint from; CAPoint3D to; } — 5 CGFloats.
    private struct MeshVertex {
        var fromX: CGFloat
        var fromY: CGFloat
        var toX: CGFloat
        var toY: CGFloat
        var toZ: CGFloat
    }

    /// CAMeshFace { unsigned int indices[4]; float w[4]; } — 32 bytes.
    private struct MeshFace {
        var index0: UInt32
        var index1: UInt32
        var index2: UInt32
        var index3: UInt32
        var weight0: Float
        var weight1: Float
        var weight2: Float
        var weight3: Float
    }

    @MainActor
    private static func applyLensWarp(to layer: CALayer) {
        let setter = NSSelectorFromString("setMeshTransform:")
        guard layer.responds(to: setter),
              let transform = makeLensMeshTransform()
        else {
            return
        }
        layer.setValue(transform, forKey: "meshTransform")
    }

    @MainActor
    private static func makeLensMeshTransform() -> AnyObject? {
        guard let meshClass = NSClassFromString("CAMeshTransform") else {
            return nil
        }
        let selector = NSSelectorFromString(
            "meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:"
        )
        guard let method = class_getClassMethod(meshClass, selector) else {
            return nil
        }
        let implementation = method_getImplementation(method)
        // NOTE: every object/pointer argument goes through raw pointers —
        // @convention(c) signatures cannot carry ARC object types
        // (NSString?/AnyObject? returns are not representable), so the
        // class, the struct buffers and the result are passed untyped and
        // re-wrapped with Unmanaged on the way out. The depth-normalization
        // argument is nil: with all z == 0 its value is moot.
        typealias MeshFactory = @convention(c) (
            UnsafeMutableRawPointer,
            Selector,
            UInt,
            UnsafeMutableRawPointer,
            UInt,
            UnsafeMutableRawPointer,
            UnsafeMutableRawPointer?
        ) -> UnsafeMutableRawPointer?
        let factory: MeshFactory = unsafeBitCast(implementation, to: MeshFactory.self)

        // 4×4 grid in unit space. Interior vertices stay identity; border
        // vertices are pulled ~3.5% toward the center so the sampled
        // backdrop magnifies gently in the middle — the static equivalent
        // of the refraction stretch of a real glass lens. z stays 0, so
        // depth normalization is irrelevant and nil is passed.
        let columns = 4
        let rows = 4
        var vertices: [MeshVertex] = []
        vertices.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let fractionX = CGFloat(column) / CGFloat(columns - 1)
                let fractionY = CGFloat(row) / CGFloat(rows - 1)
                let isBorder = row == 0 || column == 0 || row == rows - 1 || column == columns - 1
                var targetX = fractionX
                var targetY = fractionY
                if isBorder {
                    targetX += (0.5 - fractionX) * 0.035
                    targetY += (0.5 - fractionY) * 0.035
                }
                vertices.append(MeshVertex(
                    fromX: fractionX, fromY: fractionY,
                    toX: targetX, toY: targetY, toZ: 0
                ))
            }
        }

        var faces: [MeshFace] = []
        faces.reserveCapacity((columns - 1) * (rows - 1))
        for row in 0..<(rows - 1) {
            for column in 0..<(columns - 1) {
                let topLeft = UInt32(row * columns + column)
                let topRight = topLeft + 1
                let bottomLeft = topLeft + UInt32(columns)
                let bottomRight = bottomLeft + 1
                faces.append(MeshFace(
                    index0: topLeft, index1: topRight,
                    index2: bottomRight, index3: bottomLeft,
                    weight0: 1, weight1: 1, weight2: 1, weight3: 1
                ))
            }
        }

        // Hoist the counts: reading vertices.count / faces.count inside the
        // withUnsafeMutableBufferPointer closures would overlap the inout
        // access and violate exclusivity.
        let vertexCount = UInt(vertices.count)
        let faceCount = UInt(faces.count)
        return vertices.withUnsafeMutableBufferPointer { vertexBuffer in
            faces.withUnsafeMutableBufferPointer { faceBuffer in
                guard let vertexAddress = vertexBuffer.baseAddress,
                      let faceAddress = faceBuffer.baseAddress,
                      let resultPointer = factory(
                          unsafeBitCast(meshClass, to: UnsafeMutableRawPointer.self),
                          selector,
                          vertexCount,
                          UnsafeMutableRawPointer(vertexAddress),
                          faceCount,
                          UnsafeMutableRawPointer(faceAddress),
                          nil
                      )
                else {
                    return nil
                }
                // Factory methods return +0 (autoreleased); take it
                // unretained and let Swift ARC balance it from here.
                return Unmanaged<AnyObject>.fromOpaque(resultPointer).takeUnretainedValue()
            }
        }
    }
}

public struct LegacyGlassBackdropView: UIViewRepresentable {
    public init() {}

    public func makeUIView(context: Context) -> LegacyGlassBackdropUIView {
        let view = LegacyGlassBackdropUIView()
        view.isUserInteractionEnabled = false
        return view
    }

    public func updateUIView(_ uiView: LegacyGlassBackdropUIView, context: Context) {}
}

// MARK: - SwiftUI modifier (drop-in replacement for View.glassEffect)

private struct LegacyGlassModifier<S: Shape>: ViewModifier {
    let style: LegacyGlassStyle
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            ZStack {
                LegacyGlassBackdropView()

                if let tint = style.tint {
                    shape.fill(tint)
                }

                // Specular wash: brighter at the top, fading down.
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.10 : 0.16),
                            Color.white.opacity(0.02)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .clipShape(shape)
            .overlay {
                // Rim light: bright top-left edge, softer bottom-right.
                shape.stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.38 : 0.55),
                            Color.white.opacity(colorScheme == .dark ? 0.10 : 0.18),
                            Color.black.opacity(colorScheme == .dark ? 0.20 : 0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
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
//   * scrollEdgeEffectStyle / scrollEdgeEffectHidden control the soft
//     blur that scroll content slides under at a scroll edge. iOS 18 has
//     no equivalent system effect, so they are intentional no-ops (the
//     app already draws its own top bars and fade masks where needed).
//   * safeAreaBar forwards to safeAreaInset, its iOS 15 predecessor with
//     matching layout semantics for the top/bottom bars used here.
//   * tabBarMinimizeBehavior is a no-op: the iOS 18 tab bar simply stays
//     visible while scrolling.

public enum LegacyScrollEdgeEffectStyle {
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

public extension View {
    func scrollEdgeEffectStyle(_ style: LegacyScrollEdgeEffectStyle?, for edges: Edge.Set) -> some View {
        self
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
