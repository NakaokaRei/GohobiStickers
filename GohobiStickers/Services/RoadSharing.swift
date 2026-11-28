import CloudKit
import Foundation

struct SharedStamp: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var presetID: String
    let createdAt: Date
    // Older local baselines and CloudKit records omit both fields.
    var comment: String?
    var imageRevision: UUID?
}

// Only these fields leave the owner's private stamp book.
struct SharedRoadContent: Codable, Equatable, Sendable {
    var name: String
    var goals: [Goal]
    var stamps: [UUID: SharedStamp]

    init(_ road: RewardRoad) {
        name = road.name
        goals = road.goals
        stamps = [:]
        for entry in road.entries {
            // Match the private stamp book's whole-second date precision.
            let date = Date(timeIntervalSince1970: floor(entry.createdAt.timeIntervalSince1970))
            stamps[entry.id] = SharedStamp(id: entry.id, presetID: entry.presetID, createdAt: date,
                                          comment: entry.comment.isEmpty ? nil : entry.comment, imageRevision: entry.imageRevision)
        }
    }

    // Apply edits made since the last successful sync, preserving other people's additions.
    func applyingChanges(from base: Self, to local: Self) -> Self {
        var result = self
        if local.name != base.name { result.name = local.name }
        if local.goals != base.goals { result.goals = local.goals }
        for id in Set(base.stamps.keys).union(local.stamps.keys) where local.stamps[id] != base.stamps[id] {
            if let before = base.stamps[id], let after = local.stamps[id], var stamp = result.stamps[id] {
                if before.presetID != after.presetID { stamp.presetID = after.presetID }
                if before.comment != after.comment { stamp.comment = after.comment }
                if before.imageRevision != after.imageRevision { stamp.imageRevision = after.imageRevision }
                result.stamps[id] = stamp
            } else {
                result.stamps[id] = local.stamps[id]
            }
        }
        return result
    }

    func apply(to road: inout RewardRoad) {
        road.name = name
        road.goals = goals
        road.entries = road.entries.compactMap { entry in
            guard let stamp = stamps[entry.id] else { return nil }
            var updated = entry
            updated.presetID = stamp.presetID
            updated.comment = stamp.comment ?? ""
            updated.imageRevision = stamp.imageRevision
            return updated
        }
        let existing = Set(road.entries.map(\.id))
        for stamp in stamps.values.sorted(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) })
            where !existing.contains(stamp.id) {
            road.entries.append(StampEntry(id: stamp.id, presetID: stamp.presetID, comment: stamp.comment ?? "",
                                           imageRevision: stamp.imageRevision, createdAt: stamp.createdAt))
        }
    }
}

enum RoadAccess: String, Codable, CaseIterable, Sendable {
    case readOnly, readWrite

    var label: String { L10n.string(self == .readOnly ? "road.access.read" : "road.access.write") }
    var cloudPermission: CKShare.ParticipantPermission { self == .readOnly ? .readOnly : .readWrite }

    init(_ share: CKShare) {
        self = share.publicPermission == .readWrite ? .readWrite : .readOnly
    }
}

struct RoadSharingState: Codable, Equatable, Sendable {
    let zoneName: String
    let ownerName: String
    let url: URL
    var baseline: SharedRoadContent

    var access: RoadAccess? = nil
    var linkAccess: RoadAccess { access ?? .readWrite }
    var canEdit: Bool { isOwner || linkAccess == .readWrite }
    var isOwner: Bool { ownerName == CKCurrentUserDefaultName }
    var zoneID: CKRecordZone.ID { .init(zoneName: zoneName, ownerName: ownerName) }
}

struct RoadParticipant: Identifiable {
    let id: String
    let name: String
    let isOwner: Bool
    let isCurrentUser: Bool
}

@MainActor
final class RoadSharingService {
    private let imageStore: StampImageStore

    init(imageStore: StampImageStore) {
        self.imageStore = imageStore
    }

    private let container = CKContainer(identifier: CloudKitSyncService.containerIdentifier)
    private struct ZoneCache {
        var records: [CKRecord.ID: CKRecord] = [:]
        var token: CKServerChangeToken?
    }
    private var caches: [CKRecordZone.ID: ZoneCache] = [:]

    static let ownerSubscription = "owned-road-changes-v1"
    static let participantSubscription = "joined-road-changes-v1"

    func enableNotifications(forOwner owner: Bool) async throws {
        let db = owner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let id = owner ? Self.ownerSubscription : Self.participantSubscription
        do {
            _ = try await db.subscription(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            let subscription = CKDatabaseSubscription(subscriptionID: id)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await db.save(subscription)
        }
    }

    func participants(in state: RoadSharingState) async throws -> [RoadParticipant] {
        let db = state.isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: state.zoneID)
        guard let share = try await db.record(for: id) as? CKShare else { throw CloudSyncError.invalidRecord }
        let visible = share.participants.filter { $0.role == .owner || $0.acceptanceStatus == .accepted }
        return visible.sorted { lhs, rhs in
            if (lhs.role == .owner) != (rhs.role == .owner) { return lhs.role == .owner }
            return lhs.participantID < rhs.participantID
        }.enumerated().map { index, person in
            let name = person.userIdentity.nameComponents?.formatted() ?? ""
            return RoadParticipant(id: person.participantID,
                                   name: name.isEmpty ? L10n.format("road.people.unnamed", index + 1) : name,
                                   isOwner: person.role == .owner,
                                   isCurrentUser: person.participantID == share.currentUserParticipant?.participantID)
        }
    }

    func create(for road: RewardRoad, access: RoadAccess) async throws -> RoadSharingState {
        let zone = CKRecordZone(zoneName: "Road-" + road.id.uuidString)
        let db = container.privateCloudDatabase
        _ = try await db.save(zone)
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone.zoneID)
        let share: CKShare
        let initial = SharedRoadContent(road)
        do {
            guard let existing = try await db.record(for: id) as? CKShare else { throw CloudSyncError.invalidRecord }
            if existing.publicPermission != access.cloudPermission {
                existing.publicPermission = access.cloudPermission
                guard let saved = try await db.save(existing) as? CKShare else { throw CloudSyncError.invalidRecord }
                share = saved
            } else {
                share = existing
            }
        } catch let error as CKError where error.code == .unknownItem {
            // Seed the isolated zone before publishing a working link.
            let records = try await records(in: zone.zoneID, database: db)
            try await write(initial, existing: records, zone: zone.zoneID, database: db)
            let newShare = CKShare(recordZoneID: zone.zoneID)
            newShare.publicPermission = access.cloudPermission
            newShare[CKShare.SystemFieldKey.title] = road.name
            guard let saved = try await db.save(newShare) as? CKShare else { throw CloudSyncError.invalidRecord }
            share = saved
        }
        guard let url = share.url else { throw CloudSyncError.invalidRecord }
        return RoadSharingState(zoneName: zone.zoneID.zoneName, ownerName: zone.zoneID.ownerName, url: url, baseline: initial, access: RoadAccess(share))
    }

    func accept(_ metadata: CKShare.Metadata) async throws -> RoadSharingState {
        guard metadata.containerIdentifier == CloudKitSyncService.containerIdentifier,
              metadata.share.recordID.recordName == CKRecordNameZoneWideShare,
              metadata.share.recordID.zoneID.zoneName.hasPrefix("Road-"),
              let url = metadata.share.url else { throw CloudSyncError.invalidRecord }
        if metadata.participantStatus != .accepted {
            let results = try await container.accept([metadata])
            guard let result = results[metadata] else { throw CloudSyncError.invalidRecord }
            _ = try result.get()
        }
        var zone = metadata.share.recordID.zoneID
        if metadata.participantRole == .owner {
            zone = CKRecordZone.ID(zoneName: zone.zoneName, ownerName: CKCurrentUserDefaultName)
        }
        let db = metadata.participantRole == .owner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let fetched = try await records(in: zone, database: db)
        let remote = try content(in: fetched)
        try await downloadPhotos(in: remote, zone: zone, database: db)
        return RoadSharingState(zoneName: zone.zoneName, ownerName: zone.ownerName, url: url, baseline: remote, access: RoadAccess(metadata.share))
    }

    func setAccess(_ access: RoadAccess, for state: RoadSharingState) async throws {
        guard state.isOwner else { throw CKError(.permissionFailure) }
        let db = container.privateCloudDatabase
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: state.zoneID)
        guard let share = try await db.record(for: id) as? CKShare else { throw CloudSyncError.invalidRecord }
        share.publicPermission = access.cloudPermission
        _ = try await db.save(share)
        caches[state.zoneID] = nil
    }

    func disconnect(_ state: RoadSharingState) async throws {
        do {
            if state.isOwner {
                _ = try await container.privateCloudDatabase.deleteRecordZone(withID: state.zoneID)
            } else {
                let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: state.zoneID)
                _ = try await container.sharedCloudDatabase.deleteRecord(withID: id)
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) {
            // A previous request, or the owner, already removed this share.
        }
        caches[state.zoneID] = nil
    }

    func sync(_ local: SharedRoadContent, state: RoadSharingState) async throws -> (content: SharedRoadContent, access: RoadAccess) {
        let zone = state.zoneID
        let db = state.isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let records = try await records(in: zone, database: db)
        let remote = try content(in: records)
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
        let share: CKShare
        if let cached = records[shareID] as? CKShare { share = cached }
        else if let fetched = try await db.record(for: shareID) as? CKShare { share = fetched }
        else { throw CloudSyncError.invalidRecord }
        let access = RoadAccess(share)
        let merged = state.isOwner || access == .readWrite ? remote.applyingChanges(from: state.baseline, to: local) : remote
        try await downloadPhotos(in: merged, zone: zone, database: db)
        if merged != remote {
            try await write(merged, existing: records, zone: zone, database: db)
        }
        return (merged, access)
    }

    private func records(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [CKRecord.ID: CKRecord] {
        var cache = caches[zone] ?? ZoneCache()
        do {
            while true {
                let page = try await database.recordZoneChanges(
                    inZoneWith: zone, since: cache.token,
                    desiredKeys: ["name", "goals", "preset", "stampDate", "comment", "imageRevision"]
                )
                for (id, result) in page.modificationResultsByID { cache.records[id] = try result.get().record }
                for deletion in page.deletions { cache.records[deletion.recordID] = nil }
                cache.token = page.changeToken
                if !page.moreComing { break }
            }
        } catch let error as CKError where error.code == .changeTokenExpired && caches[zone] != nil {
            caches[zone] = nil
            return try await records(in: zone, database: database)
        }
        caches[zone] = cache
        return cache.records
    }

    private func content(in records: [CKRecord.ID: CKRecord]) throws -> SharedRoadContent {
        guard let root = records.values.first(where: { $0.recordType == "SharedRoad" }),
              let name = root["name"] as? String,
              let goals = root["goals"] as? Data else { throw CloudSyncError.invalidRecord }
        var content = SharedRoadContent(RewardRoad(name: name, goals: try JSONDecoder().decode([Goal].self, from: goals)))
        for record in records.values where record.recordType == "SharedStamp" {
            guard let id = UUID(uuidString: record.recordID.recordName),
                  let preset = record["preset"] as? String,
                  let date = record["stampDate"] as? Date else { throw CloudSyncError.invalidRecord }
            let revision = (record["imageRevision"] as? String).flatMap(UUID.init(uuidString:))
            content.stamps[id] = SharedStamp(id: id, presetID: preset, createdAt: date,
                                             comment: record["comment"] as? String, imageRevision: revision)
        }
        return content
    }

    private func downloadPhotos(in content: SharedRoadContent, zone: CKRecordZone.ID, database: CKDatabase) async throws {
        for stamp in content.stamps.values {
            guard let revision = stamp.imageRevision else { continue }
            let localURL = imageStore.fileURL(entryID: stamp.id, revision: revision)
            guard !FileManager.default.fileExists(atPath: localURL.path) else { continue }
            let id = CKRecord.ID(recordName: stamp.id.uuidString, zoneID: zone)
            let record = try await database.record(for: id)
            try storePhoto(from: record, for: stamp.id, revision: revision)
        }
    }

    func storePhoto(from record: CKRecord, for entryID: UUID, revision: UUID) throws {
        guard record["imageRevision"] as? String == revision.uuidString,
              let asset = record["photo"] as? CKAsset, let url = asset.fileURL else {
            throw CloudSyncError.invalidRecord
        }
        try imageStore.saveNormalizedData(Data(contentsOf: url), entryID: entryID, revision: revision)
    }

    func updatedRecord(for stamp: SharedStamp, existing record: CKRecord) throws -> CKRecord? {
        let photoChanged = record["imageRevision"] as? String != stamp.imageRevision?.uuidString
        if record["preset"] as? String != stamp.presetID || record["stampDate"] as? Date != stamp.createdAt
            || record["comment"] as? String != stamp.comment || photoChanged {
            let update = record.copy() as! CKRecord
            update["preset"] = stamp.presetID
            update["stampDate"] = stamp.createdAt
            update["comment"] = stamp.comment
            if photoChanged {
                update["imageRevision"] = stamp.imageRevision?.uuidString
                if let revision = stamp.imageRevision {
                    let url = imageStore.fileURL(entryID: stamp.id, revision: revision)
                    guard FileManager.default.fileExists(atPath: url.path) else { throw CloudSyncError.invalidRecord }
                    update["photo"] = CKAsset(fileURL: url)
                } else {
                    update["photo"] = nil
                }
            }
            return update
        }
        return nil
    }

    private func write(_ content: SharedRoadContent, existing: [CKRecord.ID: CKRecord], zone: CKRecordZone.ID, database: CKDatabase) async throws {
        let rootID = CKRecord.ID(recordName: "road", zoneID: zone)
        let root = existing[rootID] ?? CKRecord(recordType: "SharedRoad", recordID: rootID)
        var saves: [CKRecord] = []
        // Copies keep unsaved changes out of the incremental fetch cache.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let goals = try encoder.encode(content.goals)
        if root["name"] as? String != content.name || root["goals"] as? Data != goals {
            let update = root.copy() as! CKRecord
            update["name"] = content.name
            update["goals"] = goals
            saves.append(update)
        }
        for stamp in content.stamps.values {
            let id = CKRecord.ID(recordName: stamp.id.uuidString, zoneID: zone)
            let record = existing[id] ?? CKRecord(recordType: "SharedStamp", recordID: id)
            if let update = try updatedRecord(for: stamp, existing: record) { saves.append(update) }
        }
        var deletes = existing.values.compactMap { record -> CKRecord.ID? in
            guard record.recordType == "SharedStamp", let id = UUID(uuidString: record.recordID.recordName),
                  content.stamps[id] == nil else { return nil }
            return record.recordID
        }
        while !saves.isEmpty || !deletes.isEmpty {
            let batch: [CKRecord]
            if saves.first?["photo"] is CKAsset {
                batch = Array(saves.prefix(1))
            } else {
                batch = Array(saves.prefix(200).prefix { !($0["photo"] is CKAsset) })
            }
            let removals = Array(deletes.prefix(200 - batch.count))
            let result = try await database.modifyRecords(saving: batch, deleting: removals)
            for item in result.saveResults.values { _ = try item.get() }
            for item in result.deleteResults.values { try item.get() }
            saves.removeFirst(batch.count)
            deletes.removeFirst(removals.count)
        }
    }
}
