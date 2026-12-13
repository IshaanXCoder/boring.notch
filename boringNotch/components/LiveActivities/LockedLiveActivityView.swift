// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import SwiftUI

/// Separate entrance state: provider measurement always uses final geometry.
/// The native window stays opaque in alpha and never wraps desktop content.
@MainActor
final class LockedNotchOpening: ObservableObject {
    @Published var isOpen: Bool
    var measuredWidth: CGFloat = 0
    var isRetiring = false

    init(reduceMotion: Bool) { isOpen = reduceMotion }

    func needsRetraction(safeAreaWidth: CGFloat) -> Bool {
        // The fixed camera clearance (8/side) and outer inset (14/side)
        // remain even when both provider side allocations are zero.
        isOpen && measuredWidth > safeAreaWidth + 2 * 8 + 2 * 14
    }
}

struct LockedNotchOpeningView: View {
    @ObservedObject var opening: LockedNotchOpening
    let content: LockedLiveActivityView

    var body: some View {
        var revealingContent = content
        // Reuse the ordinary host's equal side frames and independent clips.
        // Only their allocation changes; height and provider pixels never scale.
        revealingContent.isExpanded = opening.isOpen
        return revealingContent
            .transaction { transaction in
                if !opening.isOpen && !opening.isRetiring {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Empty decoration for the separate secure top-notch host.
struct LockedNotchDecoration: View {
    let safeAreaWidth: CGFloat
    let height: CGFloat
    let maximumWidth: CGFloat
    var isExpanded = true
    var cornerScale: CGFloat = 1
    var silhouetteHeight: CGFloat? = nil
    var onLayoutReady: (CGFloat) -> Void = { _ in }

    var body: some View {
        NotchActivityHost(contentID: "passive-lock", safeAreaWidth: safeAreaWidth,
                          height: height, maximumWidth: max(0, maximumWidth - 28), clearance: 8,
                          isExpanded: isExpanded, collapsedWidth: max(0, safeAreaWidth - 20),
                          onLayoutReady: { onLayoutReady($0 + 28) }) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
        } trailing: {
            EmptyView()
        }
        .padding(.horizontal, 14)
        .frame(height: silhouetteHeight ?? height, alignment: .top)
        .background(.black)
        .clipShape(NotchShape(topCornerRadius: 6 * cornerScale, bottomCornerRadius: 14 * cornerScale))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Captures identity and the existing view value, never pixels or a new provider
/// factory. The renderer keeps the same structural identity during retirement.
@MainActor
final class LockedNotchRetirement {
    private(set) var activity: AnyNotchLiveActivity?
    private var owner: UUID?
    private(set) var isRetiring = false

    func capture(_ activity: AnyNotchLiveActivity?, center: LiveActivityCenter) {
        guard !isRetiring else { return }
        self.activity = activity
        owner = activity.flatMap { center.retirementOwner(for: $0.descriptor.id) }
    }

    func begin() { isRetiring = true }

    func isEligible(center: LiveActivityCenter, displayID: String) -> Bool {
        guard let activity else { return true } // host-owned passive lock icon
        guard let owner else { return false }
        return center.canRetire(activity.descriptor.id, owner: owner, on: displayID)
    }
}

/// The locked window has no route to ContentView, its expanded workspace, or
/// desktop providers. A publisher must opt into this surface for each activity.
@MainActor
struct LockedLiveActivityView: View {
    @ObservedObject var center: LiveActivityCenter
    let displayID: String
    let safeAreaWidth: CGFloat
    let height: CGFloat
    let maximumWidth: CGFloat
    let isEnabled: Bool
    var retirement: LockedNotchRetirement? = nil
    var isExpanded = true
    var cornerScale: CGFloat = 1
    var desktopIdleHeight: CGFloat? = nil
    var onLayoutReady: (CGFloat) -> Void = { _ in }

    private let outerInset: CGFloat = 14
    private let cameraClearance: CGFloat = 8

    private var protectedWidth: CGFloat { safeAreaWidth + 2 * cameraClearance }
    private var hostMaximumWidth: CGFloat { max(0, maximumWidth - 2 * outerInset) }

    private var silhouetteHeight: CGFloat {
        // External desktop idle content is 11pt, unlike its activity row.
        // Resolve selection only (never construct a desktop provider) so the
        // outgoing host ends at the actual destination's base height.
        if !isExpanded, retirement?.isRetiring == true,
           center.service.snapshot(in: LiveActivityContext(displayID: displayID)).selectedID == nil {
            return desktopIdleHeight ?? height
        }
        return height
    }

    private var selectedActivity: AnyNotchLiveActivity? {
        if let retirement, retirement.isRetiring { return retirement.activity }
        let context = LiveActivityContext(displayID: displayID, surface: .lockScreen)
        let activity = center.service.snapshot(in: context).selectedID.flatMap { center.activity(for: $0) }
        retirement?.capture(activity, center: center)
        return activity
    }

    var body: some View {
        Group {
            if isEnabled && center.session.isAwake && center.session.isSessionActive &&
                (center.session.canPresentOnLockScreen ||
                 (retirement?.isRetiring == true && retirement?.isEligible(center: center, displayID: displayID) == true)) {
                if let activity = selectedActivity {
                    let context = LiveActivityViewContext(
                        displayID: displayID, height: height,
                        maximumSideWidth: max(0, (hostMaximumWidth - protectedWidth) / 2),
                        surface: .lockScreen
                    )
                    NotchActivityHost(contentID: activity.descriptor.id,
                                      safeAreaWidth: safeAreaWidth, height: height,
                                      maximumWidth: hostMaximumWidth, clearance: cameraClearance,
                                      isExpanded: isExpanded,
                                      collapsedWidth: max(0, safeAreaWidth - 20),
                                      onLayoutReady: { onLayoutReady($0 + 2 * outerInset) }) {
                        activity.leading(context: context)
                    } trailing: {
                        activity.trailing(context: context)
                    }
                    // The surface owns outer breathing room as well as the
                    // host's camera clearance; providers never add either.
                    .padding(.horizontal, outerInset)
                    .frame(height: silhouetteHeight, alignment: .top)
                    .background(.black)
                    .clipShape(shape)
                } else {
                    LockedNotchDecoration(safeAreaWidth: safeAreaWidth, height: height,
                                           maximumWidth: maximumWidth, isExpanded: isExpanded,
                                           cornerScale: cornerScale, silhouetteHeight: silhouetteHeight,
                                           onLayoutReady: onLayoutReady)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shape: NotchShape {
        NotchShape(topCornerRadius: 6 * cornerScale, bottomCornerRadius: 14 * cornerScale)
    }
}
