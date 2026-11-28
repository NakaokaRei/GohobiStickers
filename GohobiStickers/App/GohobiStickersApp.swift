//
//  GohobiStickersApp.swift
//  GohobiStickers
//
//  Created by NakaokaRei on 2026/08/01.
//

import SwiftUI
import UIKit
import CloudKit
import OSLog

@main
struct GohobiStickersApp: App {
    @UIApplicationDelegateAdaptor(SharingAppDelegate.self) private var sharingDelegate
    @State private var store: StampStore
    @State private var isShowingLaunchExperience: Bool
    @Environment(\.scenePhase) private var scenePhase

    init() {
        _isShowingLaunchExperience = State(
            initialValue: !ProcessInfo.processInfo.arguments.contains("--ui-testing")
        )

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            let testURL = FileManager.default.temporaryDirectory
                .appending(path: "GohobiStickersUITests.json", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: testURL)
            let testStore = StampStore(fileURL: testURL)
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-goal-badges") {
                testStore.deleteGoals(at: IndexSet(integersIn: 0..<testStore.goals.count))
                let reward = ProcessInfo.processInfo.arguments.contains("--ui-testing-long-reward")
                    ? "ずっと楽しみにしていた大きな花束をごほうびに" : "はなたば"
                testStore.addGoal(interval: 1, rewardName: reward)
                testStore.addGoal(interval: 1, rewardName: "映画を観にいく")
                testStore.addEntry(presetID: "blue_hero", comment: "")
                testStore.clearCelebration()
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-long-route") {
                for _ in 0..<12 {
                    testStore.addEntry(presetID: "blue_hero", comment: "")
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-image-stamp") {
                let imageData = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 24))
                    .jpegData(withCompressionQuality: 0.8) { context in
                        UIColor.systemOrange.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
                    }
                _ = try? testStore.addEntry(
                    presetID: "blue_hero",
                    comment: "photo",
                    imageData: imageData
                )
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-join-road") {
                testStore.joinRoad {
                    try await Task.sleep(for: .seconds(6))
                    let road = RewardRoad(name: "おさんぽロード")
                    return RoadSharingState(zoneName: "test", ownerName: "test-owner",
                                            url: URL(string: "https://www.icloud.com/share/example")!,
                                            baseline: SharedRoadContent(road))
                }
            }
            _store = State(initialValue: testStore)
            return
        }
        #endif

        let imageStore = StampImageStore()
        let appStore = StampStore(
            cloudSyncService: CloudKitSyncService(imageStore: imageStore),
            widgetSnapshotStore: WidgetSnapshotStore(),
            imageStore: imageStore
        )
        _store = State(initialValue: appStore)
        sharingDelegate.store = appStore
        SharingSceneDelegate.connect(appStore)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.isJoiningRoad {
                    JoiningRoadView()
                } else {
                    ContentView()
                        .environment(store)
                }

                if isShowingLaunchExperience && !store.isJoiningRoad {
                    LaunchExperienceView {
                        withAnimation(.easeOut(duration: 0.28)) {
                            isShowingLaunchExperience = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(100)
                }
            }
            .onAppear { SharingSceneDelegate.connect(store) }
            .onChange(of: store.isJoiningRoad, initial: true) {
                if store.isJoiningRoad { isShowingLaunchExperience = false }
            }
            .alert(L10n.string("road.share.join-error"), isPresented: Binding(
                get: { store.invitationError != nil },
                set: { if !$0 { store.invitationError = nil } }
            )) {
                Button(L10n.string("common.close")) { store.invitationError = nil }
            } message: { Text(store.invitationError ?? "") }
            .preferredColorScheme(store.appearance.colorScheme)
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await store.synchronizeWithCloud()
            }
            .task(id: scenePhase == .active && store.hasSharedRoadsToSync) {
                guard scenePhase == .active, store.hasSharedRoadsToSync else { return }
                UIApplication.shared.registerForRemoteNotifications()
                var registeredRoles: Set<Bool> = []
                var retryAfter = Date.distantPast
                while !Task.isCancelled {
                    let roles = Set(store.roads.compactMap { $0.sharing?.isOwner })
                    if Date.now >= retryAfter {
                        for owner in roles.subtracting(registeredRoles) {
                            do {
                                try await store.enableRoadNotifications(forOwner: owner)
                                registeredRoles.insert(owner)
                            } catch {
                                retryAfter = .now.addingTimeInterval(60)
                                Logger.roadUpdates.error("CloudKit subscription: \(error.localizedDescription, privacy: .public)")
                            }
                        }
                    }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    await store.refreshSharedRoads()
                }
            }
        }
    }
}

extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

private extension Logger {
    static let roadUpdates = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GohobiStickers", category: "RoadUpdates")
}

final class SharingAppDelegate: NSObject, UIApplicationDelegate {
    weak var store: StampStore?

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Logger.roadUpdates.error("Push registration: \(error.localizedDescription, privacy: .public)")
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo),
              notification.containerIdentifier == CloudKitSyncService.containerIdentifier,
              let id = notification.subscriptionID,
              [RoadSharingService.ownerSubscription, RoadSharingService.participantSubscription].contains(id),
              let store, store.roads.contains(where: { $0.sharing != nil }) else {
            completionHandler(.noData)
            return
        }
        Logger.roadUpdates.debug("Received CloudKit road change notification")
        Task {
            let previous = store.data.modifiedAt
            await store.refreshSharedRoads()
            if case .failed = store.cloudSyncStatus {
                completionHandler(.failed)
            } else {
                completionHandler(store.data.modifiedAt != previous ? .newData : .noData)
            }
        }
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SharingSceneDelegate.self
        return configuration
    }
}

final class SharingSceneDelegate: NSObject, UIWindowSceneDelegate {
    private static weak var store: StampStore?
    private static var pending: [CKShare.Metadata] = []

    static func connect(_ store: StampStore) {
        Self.store = store
        let invitations = pending
        pending.removeAll()
        for invitation in invitations { receive(invitation) }
    }

    private static func receive(_ metadata: CKShare.Metadata) {
        guard let store else { pending.append(metadata); return }
        store.acceptRoad(metadata)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { Self.receive(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Self.receive(metadata)
    }
}
