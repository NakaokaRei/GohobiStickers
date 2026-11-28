import Foundation
import CloudKit
import Observation
import SwiftUI

enum StampImageChange: Sendable {
    case unchanged
    case replace(Data)
    case remove
}

@MainActor
@Observable
final class StampStore {
    private(set) var data: StampBookData
    private(set) var celebration: GoalPlacement?
    private(set) var cloudSyncStatus: CloudSyncStatus = .idle
    private let fileURL: URL
    private let cloudSyncService: (any CloudSyncing)?
    private let widgetSnapshotStore: WidgetSnapshotStore?
    private let imageStore: StampImageStore
    private var syncTask: Task<Void, Never>?
    var invitationError: String?
    private(set) var isJoiningRoad = false
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    var hasSharedRoadsToSync: Bool { cloudSyncService != nil && roads.contains { $0.sharing != nil } }
    @ObservationIgnored private lazy var roadSharing = RoadSharingService(imageStore: imageStore)
    private var isSynchronizing = false
    private var needsAnotherSync = false

    var roads: [RewardRoad] { data.roads }
    var selectedRoadID: UUID { data.selectedRoadID }
    var selectedRoad: RewardRoad { data.selectedRoad }

    var canEditSelectedRoad: Bool { selectedRoad.sharing?.canEdit ?? true }

    var entries: [StampEntry] {
        selectedRoad.entries.sorted { $0.createdAt < $1.createdAt }
    }

    var goals: [Goal] { selectedRoad.goals }
    var totalStampCount: Int { selectedRoad.entries.count }
    var appearance: AppAppearance { data.appearance }

    var goalPlacements: [GoalPlacement] {
        var total = 0
        return goals.map { goal in
            total += max(1, goal.interval)
            return GoalPlacement(goal: goal, targetCount: total)
        }
    }

    init(
        fileURL: URL? = nil,
        cloudSyncService: (any CloudSyncing)? = nil,
        widgetSnapshotStore: WidgetSnapshotStore? = nil,
        imageStore: StampImageStore? = nil
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        self.cloudSyncService = cloudSyncService
        self.widgetSnapshotStore = widgetSnapshotStore
        self.imageStore = imageStore ?? StampImageStore(
            directoryURL: self.fileURL.deletingLastPathComponent()
                .appending(path: "StampImages", directoryHint: .isDirectory)
        )
        self.data = Self.load(from: self.fileURL) ?? .initial
        self.imageStore.removeUnreferencedImages(in: self.data)
        publishWidgetSnapshot()
    }

    @discardableResult
    func addEntry(presetID: String, comment: String) -> UUID? {
        try? addEntry(presetID: presetID, comment: comment, imageData: nil)
    }

    @discardableResult
    func addEntry(presetID: String, comment: String, imageData: Data?) throws -> UUID {
        guard canEditSelectedRoad else { throw CKError(.permissionFailure) }
        let entryID = UUID()
        let revision = imageData.map { _ in UUID() }
        if let imageData, let revision {
            try imageStore.saveNormalizedData(imageData, entryID: entryID, revision: revision)
        }
        return addEntry(
            id: entryID,
            presetID: presetID,
            comment: comment,
            imageRevision: revision
        )
    }

    private func addEntry(
        id: UUID = UUID(),
        presetID: String,
        comment: String,
        imageRevision: UUID?
    ) -> UUID {
        guard let roadIndex = editableRoadIndex else {
            preconditionFailure("A selected reward road must always exist.")
        }
        let completedGoal = goalPlacements.first { $0.targetCount == totalStampCount + 1 }
        let entry = StampEntry(
            id: id,
            presetID: presetID,
            comment: comment.trimmingCharacters(in: .whitespacesAndNewlines),
            imageRevision: imageRevision
        )
        data.roads[roadIndex].entries.append(entry)
        persistLocalChange()
        celebration = completedGoal
        return entry.id
    }

    func updateEntry(id: UUID, presetID: String, comment: String) {
        try? updateEntry(
            id: id,
            presetID: presetID,
            comment: comment,
            imageChange: .unchanged
        )
    }

    func updateEntry(
        id: UUID,
        presetID: String,
        comment: String,
        imageChange: StampImageChange
    ) throws {
        guard
            let roadIndex = editableRoadIndex,
            let entryIndex = data.roads[roadIndex].entries.firstIndex(where: { $0.id == id })
        else { return }

        let imageRevision: UUID?
        switch imageChange {
        case .unchanged:
            imageRevision = data.roads[roadIndex].entries[entryIndex].imageRevision
        case .replace(let sourceData):
            let revision = UUID()
            try imageStore.saveNormalizedData(sourceData, entryID: id, revision: revision)
            imageRevision = revision
        case .remove:
            imageRevision = nil
        }

        data.roads[roadIndex].entries[entryIndex].presetID = presetID
        data.roads[roadIndex].entries[entryIndex].comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        data.roads[roadIndex].entries[entryIndex].imageRevision = imageRevision
        persistLocalChange()
        imageStore.removeUnreferencedImages(in: data)
    }

    func deleteEntry(id: UUID) {
        guard let roadIndex = editableRoadIndex else { return }
        data.roads[roadIndex].entries.removeAll { $0.id == id }
        persistLocalChange()
        imageStore.removeUnreferencedImages(in: data)
    }

    func addGoal(interval: Int, rewardName: String) {
        guard let roadIndex = editableRoadIndex else { return }
        data.roads[roadIndex].goals.append(
            Goal(interval: max(1, interval), rewardName: normalizedRewardName(rewardName))
        )
        persistLocalChange()
    }

    func updateGoal(id: UUID, interval: Int, rewardName: String) {
        guard
            let roadIndex = editableRoadIndex,
            let goalIndex = data.roads[roadIndex].goals.firstIndex(where: { $0.id == id })
        else { return }
        data.roads[roadIndex].goals[goalIndex].interval = max(1, interval)
        data.roads[roadIndex].goals[goalIndex].rewardName = normalizedRewardName(rewardName)
        persistLocalChange()
    }

    func deleteGoals(at offsets: IndexSet) {
        guard let roadIndex = editableRoadIndex else { return }
        data.roads[roadIndex].goals.remove(atOffsets: offsets)
        persistLocalChange()
    }

    func restoreGoals(_ indexedGoals: [(offset: Int, goal: Goal)]) {
        guard let roadIndex = editableRoadIndex else { return }
        for item in indexedGoals.sorted(by: { $0.offset < $1.offset }) {
            data.roads[roadIndex].goals.insert(
                item.goal,
                at: min(item.offset, data.roads[roadIndex].goals.count)
            )
        }
        persistLocalChange()
    }

    func moveGoals(from source: IndexSet, to destination: Int) {
        guard let roadIndex = editableRoadIndex else { return }
        data.roads[roadIndex].goals.move(fromOffsets: source, toOffset: destination)
        persistLocalChange()
    }

    @discardableResult
    func addRoad(name: String) -> UUID {
        let road = RewardRoad(name: normalizedRoadName(name))
        data.roads.append(road)
        data.selectedRoadID = road.id
        celebration = nil
        persistLocalChange()
        return road.id
    }

    func selectRoad(id: UUID) {
        guard data.roads.contains(where: { $0.id == id }), data.selectedRoadID != id else {
            return
        }
        data.selectedRoadID = id
        celebration = nil
        persistLocalChange()
    }

    func updateRoad(id: UUID, name: String) {
        guard let index = data.roads.firstIndex(where: { $0.id == id }) else { return }
        guard data.roads[index].sharing?.canEdit != false else { return }
        data.roads[index].name = normalizedRoadName(name)
        persistLocalChange()
    }

    func deleteRoad(id: UUID) {
        guard data.roads.count > 1, let index = data.roads.firstIndex(where: { $0.id == id }) else {
            return
        }
        let wasSelected = data.selectedRoadID == id
        data.roads.remove(at: index)
        if wasSelected {
            data.selectedRoadID = data.roads[min(index, data.roads.count - 1)].id
        }
        celebration = nil
        persistLocalChange()
        imageStore.removeUnreferencedImages(in: data)
    }

    func setAppearance(_ appearance: AppAppearance) {
        data.appearance = appearance
        persistLocalChange()
    }

    func clearCelebration() {
        celebration = nil
    }

    func goalShareCardData(for placement: GoalPlacement) -> GoalShareCardData? {
        guard let currentPlacement = goalPlacements.first(where: { $0.id == placement.id }) else {
            return nil
        }

        let currentEntries = entries
        let rangeEnd = currentPlacement.targetCount
        let interval = max(1, currentPlacement.goal.interval)
        let rangeStart = rangeEnd - interval + 1
        let lowerBound = rangeStart - 1

        guard
            rangeStart > 0,
            currentEntries.count >= rangeEnd,
            currentEntries.indices.contains(lowerBound),
            currentEntries.indices.contains(rangeEnd - 1)
        else {
            return nil
        }

        let cardEntries = Array(currentEntries[lowerBound..<rangeEnd])
        guard cardEntries.count == interval, let achievedAt = cardEntries.last?.createdAt else {
            return nil
        }

        return GoalShareCardData(
            placement: currentPlacement,
            entries: cardEntries,
            rangeStart: rangeStart,
            rangeEnd: rangeEnd,
            achievedAt: achievedAt
        )
    }

    func shareRoad(id: UUID, access: RoadAccess) async throws -> URL {
        guard let road = roads.first(where: { $0.id == id }) else { throw CloudSyncError.invalidRecord }
        if let sharing = road.sharing { return sharing.url }
        let state = try await roadSharing.create(for: road, access: access)
        guard let index = roads.firstIndex(where: { $0.id == id }) else { throw CloudSyncError.invalidRecord }
        data.roads[index].sharing = state
        persistLocalChange()
        return state.url
    }

    func setRoadAccess(_ access: RoadAccess, id: UUID) async throws {
        guard let state = roads.first(where: { $0.id == id })?.sharing else { throw CloudSyncError.invalidRecord }
        try await roadSharing.setAccess(access, for: state)
        guard let index = roads.firstIndex(where: { $0.id == id }), data.roads[index].sharing?.url == state.url else { return }
        data.roads[index].sharing?.access = access
        persistLocalChange()
    }

    func disconnectRoad(id: UUID) async throws {
        guard let state = roads.first(where: { $0.id == id })?.sharing else { return }
        try await roadSharing.disconnect(state)
        guard let index = roads.firstIndex(where: { $0.id == id }), data.roads[index].sharing?.url == state.url else { return }
        data.roads[index].sharing = nil
        persistLocalChange()
    }

    func acceptRoad(_ metadata: CKShare.Metadata) {
        joinRoad { try await self.roadSharing.accept(metadata) }
    }

    func joinRoad(load: @escaping @MainActor () async throws -> RoadSharingState) {
        joinTask?.cancel()
        invitationError = nil
        isJoiningRoad = true
        joinTask = Task {
            defer {
                if !Task.isCancelled {
                    isJoiningRoad = false
                    joinTask = nil
                }
            }
            do {
                let state = try await load()
                guard !Task.isCancelled else { return }
                if let index = roads.firstIndex(where: { $0.sharing?.url == state.url }) {
                    if data.roads[index].sharing?.linkAccess != state.linkAccess {
                        data.roads[index].sharing?.access = state.linkAccess
                        persistLocalChange()
                    }
                    selectRoad(id: data.roads[index].id)
                    scheduleCloudSync()
                    return
                }
                var road = RewardRoad(name: state.baseline.name)
                state.baseline.apply(to: &road)
                road.sharing = state
                data.roads.append(road)
                data.selectedRoadID = road.id
                celebration = nil
                persistLocalChange()
            } catch {
                if !Task.isCancelled { invitationError = error.localizedDescription }
            }
        }
    }

    private func synchronizeSharedRoads() async -> Error? {
        var lastError: Error?
        for road in roads {
            guard let state = road.sharing else { continue }
            let snapshot = SharedRoadContent(road)
            do {
                let (remote, access) = try await roadSharing.sync(snapshot, state: state)
                guard let index = roads.firstIndex(where: { $0.id == road.id }),
                      data.roads[index].sharing == state else { continue }
                let current = SharedRoadContent(data.roads[index])
                let merged = state.isOwner || access == .readWrite ? remote.applyingChanges(from: snapshot, to: current) : remote
                if remote != state.baseline || merged != current || state.linkAccess != access {
                    data.roads[index].sharing?.access = access
                    merged.apply(to: &data.roads[index])
                    data.roads[index].sharing?.baseline = remote
                    data.modifiedAt = .now
                    save()
                }
            } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
                if let index = roads.firstIndex(where: { $0.id == road.id }), data.roads[index].sharing?.url == state.url {
                    data.roads[index].sharing = nil
                    data.modifiedAt = .now
                    save()
                }
            } catch {
                lastError = error
            }
        }
        return lastError
    }

    func participants(in state: RoadSharingState) async throws -> [RoadParticipant] {
        try await roadSharing.participants(in: state)
    }

    func enableRoadNotifications(forOwner owner: Bool) async throws {
        try await roadSharing.enableNotifications(forOwner: owner)
    }

    func refreshSharedRoads() async {
        guard !isSynchronizing else {
            needsAnotherSync = true
            return
        }
        isSynchronizing = true
        let previous = data.modifiedAt
        if let error = await synchronizeSharedRoads() { cloudSyncStatus = .failed(error.localizedDescription) }
        isSynchronizing = false
        if previous != data.modifiedAt || needsAnotherSync { await synchronizeWithCloud() }
    }

    func synchronizeWithCloud() async {
        guard let cloudSyncService else { return }
        guard !isSynchronizing else {
            needsAnotherSync = true
            return
        }

        isSynchronizing = true
        cloudSyncStatus = .syncing

        repeat {
            needsAnotherSync = false
            let sharingError = await synchronizeSharedRoads()
            let snapshot = data

            do {
                let outcome = try await cloudSyncService.synchronize(snapshot)
                switch outcome {
                case .downloaded(let remoteData, let date):
                    if data.modifiedAt <= snapshot.modifiedAt {
                        data = remoteData
                        save()
                        imageStore.removeUnreferencedImages(in: data)
                    } else {
                        needsAnotherSync = true
                    }
                    cloudSyncStatus = .synced(date)
                case .uploaded(let date), .unchanged(let date):
                    cloudSyncStatus = .synced(date)
                }
            } catch CloudSyncError.accountUnavailable {
                cloudSyncStatus = .accountUnavailable
            } catch {
                let cocoaError = error as NSError
                cloudSyncStatus = .failed(
                    "\(cocoaError.localizedDescription) [\(cocoaError.domain):\(cocoaError.code)]"
                )
            }

            if let sharingError { cloudSyncStatus = .failed(sharingError.localizedDescription) }
            if data.modifiedAt > snapshot.modifiedAt {
                needsAnotherSync = true
            }
        } while needsAnotherSync

        isSynchronizing = false
    }

    func save() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(data).write(to: fileURL, options: .atomic)
        } catch {
            assertionFailure(L10n.format("error.persistence", error.localizedDescription))
        }
        publishWidgetSnapshot()
    }

    func image(for entry: StampEntry) -> UIImage? {
        imageStore.image(for: entry)
    }

    func prepareImageData(_ sourceData: Data) throws -> Data {
        try imageStore.normalizedJPEG(from: sourceData)
    }

    func prepareImageDataInBackground(_ sourceData: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try StampImageStore.normalizedJPEGData(from: sourceData)
        }.value
    }

    private func persistLocalChange() {
        data.modifiedAt = .now
        save()
        scheduleCloudSync()
    }

    private func scheduleCloudSync() {
        guard cloudSyncService != nil else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await self?.synchronizeWithCloud()
        }
    }

    private func publishWidgetSnapshot() {
        guard let widgetSnapshotStore else { return }
        WidgetSnapshotPublisher.publish(data, to: widgetSnapshotStore)
    }

    private func normalizedRewardName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("default.reward.generic") : trimmed
    }

    private func normalizedRoadName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("road.untitled.name") : trimmed
    }

    private var editableRoadIndex: Int? {
        guard canEditSelectedRoad else { return nil }
        return data.roads.firstIndex(where: { $0.id == data.selectedRoadID })
    }

    private static func load(from url: URL) -> StampBookData? {
        guard let storedData = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var decoded = try? decoder.decode(StampBookData.self, from: storedData) else { return nil }

        if decoded.modifiedAt == .distantPast {
            decoded.modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now
        }
        return decoded
    }

    private static func defaultFileURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appending(path: "GohobiStickers", directoryHint: .isDirectory)
            .appending(path: "stamp-book.json", directoryHint: .notDirectory)
    }
}
