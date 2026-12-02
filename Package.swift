// swift-tools-version: 5.9
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import PackageDescription

// A focused, dependency-free test seam for the activity host and package loader.
// The application itself continues to build with boringNotch.xcodeproj.
let package = Package(
    name: "BoringNotchActivityHost",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "LockScreenWidgetModels",
            path: "boringNotch/components/LockScreenWidgets",
            sources: ["LockScreenWidgetDescriptor.swift", "LockScreenWidgetAppearance.swift",
                      "LockScreenWidgetConfiguration.swift"]
        ),
        .testTarget(
            name: "LockScreenWidgetTests",
            dependencies: ["LockScreenWidgetModels"],
            path: "boringNotchTests/LockScreenWidgets",
            sources: ["LockScreenWidgetTests.swift"]
        ),
        .target(
            name: "boringNotch",
            path: "boringNotch/components/LiveActivities",
            exclude: ["BoringBattery.swift", "MarqueeTextView.swift",
                      "BuiltinLiveActivityViews.swift", "BluetoothNoticeManager.swift", "Extensions/ExtensionManager.swift"],
            sources: ["Core", "LiveActivityCenter.swift", "NotchActivityHost.swift", "NotchActivityLayoutMetrics.swift",
                      "LockedLiveActivityView.swift", "NotificationActivitySource.swift", "MusicActivitySource.swift",
                      "BatteryActivitySource.swift", "OSDActivitySource.swift", "FaceActivitySource.swift",
                      "BluetoothActivitySource.swift", "BluetoothNoticeLabel.swift",
                      "Extensions/ExtensionActivity.swift", "Extensions/ExtensionActivityDescriptor.swift",
                      "Extensions/ExtensionArchive.swift", "Extensions/ExtensionInstallation.swift",
                      "Extensions/ExtensionPackage.swift", "Extensions/ExtensionRuntime.swift",
                      "Extensions/ExtensionSneakPeekDescriptor.swift", "Extensions/ExtensionSneakPeek.swift",
                      "Extensions/ExtensionTabDescriptor.swift", "Extensions/ExtensionTabRegistry.swift",
                      "Extensions/ExtensionTab.swift",
                      "Extensions/ExtensionCatalog.swift", "Extensions/ExtensionStore.swift",
                      "Extensions/ExtensionStoreTransfer.swift"]
        ),
        .testTarget(
            name: "ActivityHostTests",
            dependencies: ["boringNotch"],
            path: "boringNotchTests",
            exclude: ["LockScreenWidgets", "BundleIDResolverTests.swift", "CalendarBoundaryTests.swift", "CameraLifecycleTests.swift",
                      "MeetingLinkDetectorTests.swift", "NotchUIEventTests.swift", "NotificationPanelDetectionTests.swift",
                      "NowPlayingAvailabilityTests.swift", "OTPDetectorTests.swift", "PearWebSocketRequestTests.swift",
                      "PreferenceCompatibilityTests.swift"],
            sources: ["LiveActivityServiceTests.swift", "ReconcilingActivitySourceTests.swift",
                      "NotificationActivitySourceTests.swift", "MusicActivitySourceTests.swift", "BatteryActivitySourceTests.swift",
                      "OSDActivitySourceTests.swift", "FaceActivitySourceTests.swift", "BluetoothNoticeTests.swift",
                      "LowerSneakPeekStoreTests.swift", "BuiltinLowerSneakPeekAdapterTests.swift",
                      "NotchHoverRegionTests.swift", "LowerMusicLabelTests.swift",
                      "NotchActivityLayoutTests.swift", "ExtensionArchiveTests.swift",
                      "ExtensionPackageTests.swift", "ExtensionActivityDescriptorTests.swift", "LiveActivityCenterTests.swift",
                      "ExtensionCatalogTests.swift", "ExtensionStoreTransferTests.swift", "LockedLiveActivityViewTests.swift",
                      "ExtensionTabDescriptorTests.swift", "ExtensionTabRegistryTests.swift", "ExtensionTabScaleTests.swift",
                      "ExtensionTabInteractionTests.swift", "ExtensionSneakPeekDescriptorTests.swift",
                      "NotchWorkspaceLayoutTests.swift", "ExtensionSneakPeekHostTests.swift"]
        )
    ]
)
