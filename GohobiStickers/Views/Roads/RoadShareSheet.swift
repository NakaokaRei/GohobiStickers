import CoreImage.CIFilterBuiltins
import SwiftUI

struct RoadShareSheet: View {
    let road: RewardRoad
    @Environment(StampStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDisconnect = false
    @State private var error: String?
    @State private var access: RoadAccess = .readWrite
    @State private var pendingAccess: RoadAccess?
    @State private var isPreparing = false

    private var sharing: RoadSharingState? { store.roads.first(where: { $0.id == road.id })?.sharing }
    private var disconnectTitle: String { L10n.string(sharing?.isOwner == true ? "road.share.stop" : "road.share.leave") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 16) {
                        ShareCompanions()
                            .frame(height: 64)
                        Text(road.name)
                            .font(.system(.title2, design: .rounded, weight: .heavy))
                            .multilineTextAlignment(.center)
                        if let url = sharing?.url {
                            ShareQRCode(url: url).equatable()
                        }
                        Divider()
                        if sharing?.isOwner != false {
                            accessSelector
                        } else if let sharing {
                            Text(sharing.linkAccess.label).font(.headline)
                        }
                        Text(L10n.string("road.share.notice"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity)
                    .background(AppColors.surface, in: RoundedRectangle(cornerRadius: 26))
                    .overlay {
                        RoundedRectangle(cornerRadius: 26)
                            .strokeBorder(AppColors.route, style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
                            .padding(5)
                            .allowsHitTesting(false)
                    }

                    if isPreparing {
                        ProgressView().controlSize(.large)
                    } else if let sharing {
                        ShareLink(item: sharing.url) {
                            primaryLabel("road.share.send", icon: "square.and.arrow.up")
                        }
                        NavigationLink {
                            RoadParticipantsView(sharing: sharing)
                        } label: {
                            HStack {
                                Label(L10n.string("road.people.title"), systemImage: "person.2.fill")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }
                            .padding()
                            .background(AppColors.surface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        Button(disconnectTitle, role: .destructive) { confirmDisconnect = true }
                            .font(.footnote.bold())
                            .padding(.vertical, 8)
                    } else {
                        Button {
                            isPreparing = true
                            error = nil
                            Task {
                                defer { isPreparing = false }
                                do { _ = try await store.shareRoad(id: road.id, access: access) }
                                catch { self.error = error.localizedDescription }
                            }
                        } label: {
                            primaryLabel("road.share.create", icon: "qrcode")
                        }
                        .accessibilityIdentifier("road-share-create")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .frame(maxWidth: 440)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(AppColors.background.ignoresSafeArea())
            .foregroundStyle(AppColors.ink)
            .navigationTitle(L10n.string("road.share.title"))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(disconnectTitle, isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button(disconnectTitle, role: .destructive) {
                    isPreparing = true
                    Task {
                        defer { isPreparing = false }
                        do {
                            try await store.disconnectRoad(id: road.id)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            } message: {
                Text(L10n.string(sharing?.isOwner == true ? "road.share.stop-notice" : "road.share.leave-notice"))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("common.close")) { dismiss() }
                }
            }
        }
    }

    private var accessSelector: some View {
        let selection = pendingAccess ?? sharing?.linkAccess ?? access
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.string("road.access.title"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if pendingAccess != nil {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(L10n.string("road.access.saving"))
                }
            }
            HStack(spacing: 4) {
                ForEach(RoadAccess.allCases, id: \.self) { mode in
                    Button {
                        selectAccess(mode)
                    } label: {
                        Text(mode.label)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(selection == mode ? AppColors.surfaceHighlight : .clear, in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == mode ? .isSelected : [])
                    .accessibilityIdentifier("road-access-" + mode.rawValue)
                }
            }
            .padding(3)
            .background(AppColors.emptyNode.opacity(0.7), in: Capsule())
        }
    }

    private func selectAccess(_ mode: RoadAccess) {
        guard pendingAccess == nil, !isPreparing else { return }
        guard let sharing else { access = mode; return }
        guard sharing.isOwner, sharing.linkAccess != mode else { return }
        pendingAccess = mode
        error = nil
        Task {
            defer { pendingAccess = nil }
            do { try await store.setRoadAccess(mode, id: road.id) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func primaryLabel(_ key: String, icon: String) -> some View {
        Label(L10n.string(key), systemImage: icon)
            .font(.system(.headline, design: .rounded, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.82))
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity)
            .background(AppColors.sun.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
    }

    static func qrImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct ShareQRCode: View, Equatable {
    let url: URL

    var body: some View {
        if let qr = RoadShareSheet.qrImage(for: url) {
            Image(uiImage: qr)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 220)
                .padding(24)
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel(L10n.string("road.share.qr"))
        }
    }
}

private struct RoadParticipantsView: View {
    let sharing: RoadSharingState
    @Environment(StampStore.self) private var store
    @State private var people: [RoadParticipant]?
    @State private var error: String?

    var body: some View {
        List {
            if let people {
                ForEach(people) { person in
                    HStack {
                        Text(person.name)
                        Spacer()
                        if person.isOwner { Text(L10n.string("road.people.owner")).foregroundStyle(.secondary) }
                        if person.isCurrentUser { Text(L10n.string("road.people.you")).foregroundStyle(.secondary) }
                    }
                }
            } else if error == nil {
                ProgressView()
            }
            if let error {
                Text(error)
                Button(L10n.string("road.people.retry")) { Task { await load() } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.background)
        .navigationTitle(L10n.string("road.people.title"))
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            people = try await store.participants(in: sharing)
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct ShareCompanions: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        CompanionArtwork(companion: .rabbits)
            .brightness(colorScheme == .dark ? 0.55 : 0)
            .accessibilityHidden(true)
    }
}

struct JoiningRoadView: View {
    var body: some View {
        VStack(spacing: 20) {
            ShareCompanions()
                .frame(height: 110)
            Text(L10n.string("road.share.joining"))
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(AppColors.ink)
                .multilineTextAlignment(.center)
            ProgressView()
                .tint(AppColors.coral)
                .accessibilityHidden(true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppColors.background.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("joining-road-screen")
    }
}
