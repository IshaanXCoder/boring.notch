// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import SwiftUI

/// The sole owner of collapsed-activity geometry. Activities supply their two
/// content regions without spacers for the camera cutout or notch padding.
///
/// Each region is measured at its ideal width, allocated an equal share of the
/// available window width, and clipped independently. Content can fade or
/// resize without ever crossing the center safe area. The equal allocations
/// also keep the physical cutout centered for one-sided activities.
struct NotchActivityHost<Leading: View, Trailing: View>: View {
    let contentID: AnyHashable
    let safeAreaWidth: CGFloat
    let height: CGFloat
    let maximumWidth: CGFloat
    let clearance: CGFloat
    let isExpanded: Bool
    let collapsedWidth: CGFloat?
    let onWidthChange: (CGFloat) -> Void
    let onLayoutReady: (CGFloat) -> Void
    private let leading: Leading
    private let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measurement: ActivitySideWidthMeasurement?

    private var idealWidths: ActivitySideWidths {
        ActivitySideWidthCache.resolve(for: contentID, height: height, measurement: measurement)
    }

    init(
        contentID: AnyHashable,
        safeAreaWidth: CGFloat,
        height: CGFloat,
        maximumWidth: CGFloat,
        clearance: CGFloat = 8,
        isExpanded: Bool = true,
        collapsedWidth: CGFloat? = nil,
        onWidthChange: @escaping (CGFloat) -> Void = { _ in },
        onLayoutReady: @escaping (CGFloat) -> Void = { _ in },
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.contentID = contentID
        self.safeAreaWidth = safeAreaWidth
        self.height = height
        self.maximumWidth = maximumWidth
        self.clearance = clearance
        self.isExpanded = isExpanded
        self.collapsedWidth = collapsedWidth
        self.onWidthChange = onWidthChange
        self.onLayoutReady = onLayoutReady
        self.leading = leading()
        self.trailing = trailing()
    }

    private var metrics: NotchActivityLayoutMetrics {
        NotchActivityLayoutMetrics(
            safeAreaWidth: safeAreaWidth,
            height: height,
            maximumWidth: maximumWidth,
            clearance: clearance,
            leadingWidth: idealWidths.leading,
            trailingWidth: idealWidths.trailing
        )
    }

    private var expandedWidth: CGFloat {
        metrics.sideWidth > 0 ? metrics.width : (collapsedWidth ?? metrics.width)
    }

    var body: some View {
        HStack(spacing: 0) {
            region(.leading, alignment: .leading, content: leading)

            Color.clear
                .frame(width: metrics.protectedWidth, height: metrics.height)
                .accessibilityHidden(true)
                .allowsHitTesting(false)

            region(.trailing, alignment: .trailing, content: trailing)
        }
        .fixedSize()
        // The transparent protected center keeps its full camera clearance.
        // Only the silhouette's allocation contracts to the desktop idle base;
        // provider pixels retain their size and independent side clips.
        .frame(width: isExpanded ? expandedWidth : (collapsedWidth ?? metrics.protectedWidth))
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: ActivityHostWidthKey.self,
                    value: ActivityHostLayout(width: geometry.size.width, finalWidth: expandedWidth,
                                              isMeasured: measurement?.id == contentID)
                )
            }
        }
        .onPreferenceChange(ActivityIdealWidthsKey.self) { measurements in
            // An outgoing view remains alive during its transition. Only the
            // selected activity may update the current layout measurement.
            guard let leading = measurements[ActivityRegionKey(id: contentID, side: .leading)],
                  let trailing = measurements[ActivityRegionKey(id: contentID, side: .trailing)]
            else { return }
            let next = ActivitySideWidths(leading: leading, trailing: trailing)
            ActivitySideWidthCache.store(next, for: contentID, height: height)
            let nextMeasurement = ActivitySideWidthMeasurement(id: contentID, height: height, widths: next)
            guard nextMeasurement != measurement else { return }
            measurement = nextMeasurement
        }
        .onPreferenceChange(ActivityHostWidthKey.self) { layout in
            let width = layout.width
            onWidthChange(width)
            // The first preference can describe the unmeasured zero-side host.
            // Secure entry needs the subsequent layout's final ideal width,
            // even while its actual side frames remain collapsed.
            if layout.isMeasured, layout.finalWidth == expandedWidth {
                onLayoutReady(layout.finalWidth)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: metrics.sideWidth)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: contentID)
        .transaction { transaction in
            // An ancestor may animate its selection or layout too. Removing
            // that inherited transaction is necessary for Reduce Motion.
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func region<Content: View>(
        _ side: ActivitySide,
        alignment: Alignment,
        content: Content
    ) -> some View {
        ZStack(alignment: alignment) {
            // The inner stack supplies a measurable zero-width region even
            // for EmptyView, without rendering a hidden duplicate provider.
            ZStack { content }
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: metrics.height)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: ActivityIdealWidthsKey.self,
                            value: [ActivityRegionKey(id: contentID, side: side): geometry.size.width]
                        )
                    }
                }
                .id(contentID)
                .transition(.opacity)
        }
        .frame(width: isExpanded ? metrics.sideWidth : 0, height: metrics.height, alignment: alignment)
        .clipped()
        // Keep providers measurable, but reveal them with the sideWidth
        // animation instead of exposing opaque icons on the first measurement.
        // Cached widths start visible; Reduce Motion uses the same gate without
        // animation. Keep this outside the content's identity transition.
        .opacity(metrics.sideWidth > 0 ? 1 : 0)
             .animation(
                 reduceMotion ? nil : .easeInOut(duration: 0.3),
                 value: metrics.sideWidth > 0
             )
        .contentShape(Rectangle())
    }
}

struct ActivitySideWidths: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
}

struct ActivitySideWidthMeasurement: Equatable {
    let id: AnyHashable
    let height: CGFloat
    let widths: ActivitySideWidths
}

/// Last measured side widths per activity and height. Hosts are torn down on
/// every open/close, so `@State` alone cannot carry the measurement across.
@MainActor
enum ActivitySideWidthCache {
    private struct Key: Hashable {
        let id: AnyHashable
        let height: CGFloat
    }

    private static var storage: [Key: ActivitySideWidths] = [:]

    static func resolve(
        for id: AnyHashable,
        height: CGFloat,
        measurement: ActivitySideWidthMeasurement?
    ) -> ActivitySideWidths {
        if let measurement, measurement.id == id, measurement.height == height {
            return measurement.widths
        }
        // Resolve the incoming identity during body evaluation, not in an
        // onChange callback one layout later. @State can outlive a selection.
        if let cached = storage[Key(id: id, height: height)] {
            return cached
        }
        // A first-time interrupt has no measurement yet. Keep the allocated
        // space until it measures rather than collapsing through zero first.
        return measurement?.widths ?? ActivitySideWidths()
    }

    static func store(_ widths: ActivitySideWidths, for id: AnyHashable, height: CGFloat) {
        storage[Key(id: id, height: height)] = widths
    }
}

private enum ActivitySide: Hashable {
    case leading
    case trailing
}

private struct ActivityRegionKey: Hashable {
    let id: AnyHashable
    let side: ActivitySide
}

private struct ActivityIdealWidthsKey: PreferenceKey {
    static var defaultValue: [ActivityRegionKey: CGFloat] { [:] }

    static func reduce(value: inout [ActivityRegionKey: CGFloat], nextValue: () -> [ActivityRegionKey: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

private struct ActivityHostLayout: Equatable {
    var width: CGFloat = 0
    var finalWidth: CGFloat = 0
    var isMeasured = false
}

private struct ActivityHostWidthKey: PreferenceKey {
    static var defaultValue: ActivityHostLayout { ActivityHostLayout() }

    static func reduce(value: inout ActivityHostLayout, nextValue: () -> ActivityHostLayout) {
        let next = nextValue()
        value.width = max(value.width, next.width)
        value.finalWidth = max(value.finalWidth, next.finalWidth)
        value.isMeasured = value.isMeasured || next.isMeasured
    }
}
