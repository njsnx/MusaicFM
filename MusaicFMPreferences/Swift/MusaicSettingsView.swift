import AppKit
import SwiftUI

/// The settings UI keeps the same artwork-first composition as the AppKit app.
/// AppKit still owns the renderer; SwiftUI owns only settings controls and state.
struct MusaicSettingsView: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            MusaicSettingsHeading()
            MusaicServicePicker(service: model.service, locked: model.locked, select: model.selectService)
            HStack(alignment: .top, spacing: 28) {
                MusaicPreviewPanel(preview: model.preview)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    MusaicSettingsInspector(model: model)
                }
                .scrollIndicators(.hidden)
                .frame(width: 300)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            MusaicSettingsFooter(
                saving: model.saving,
                canSave: !model.locked && !model.busy && (model.service != 2 || model.spotifyConnected),
                save: model.save
            )
        }
        .padding(24)
        .frame(minWidth: 920, minHeight: 700)
    }
}

private struct MusaicSettingsHeading: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("MusaicFM").font(.title2).fontWeight(.semibold)
            Text("Screensaver settings").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private enum MusaicServiceOption: Int, CaseIterable, Identifiable {
    case lastfm = 0
    case spotify = 2
    case appleMusic = 6

    var id: Int { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .lastfm: "Last.fm"
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        }
    }
}

private struct MusaicServicePicker: View {
    let service: Int
    let locked: Bool
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(MusaicServiceOption.allCases) { option in
                MusaicServiceButton(option: option, selected: service == option.rawValue) {
                    select(option.rawValue)
                }
            }
        }
        .disabled(locked)
    }
}

private struct MusaicServiceButton: View {
    let option: MusaicServiceOption
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MusaicServiceGlyph(option: option)
                    .frame(width: 22, height: 22)
                Text(option.title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("musaic.service.\(option.rawValue)")
    }
}

private struct MusaicServiceGlyph: View {
    let option: MusaicServiceOption
    private static let musicIcon: NSImage = {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "music.note", accessibilityDescription: "Apple Music") ?? NSImage()
    }()

    var body: some View {
        switch option {
        case .lastfm:
            Image("lastfm-symbol").resizable().scaledToFit()
        case .spotify:
            Image("spotify-symbol").resizable().scaledToFit()
        case .appleMusic:
            Image(nsImage: Self.musicIcon).resizable().scaledToFit()
        }
    }
}

private struct MusaicPreviewPanel: View {
    let preview: MusaicFMView

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preview").font(.caption).foregroundStyle(.secondary)
            MusaicArtworkPreview(preview: preview)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Album artwork preview")
                .accessibilityIdentifier("musaic.preview")
        }
    }
}

/// Returning the same view preserves loaded images and animation state through
/// SwiftUI updates. Updating a control never creates a second provider request.
struct MusaicArtworkPreview: NSViewRepresentable {
    let preview: MusaicFMView

    func makeNSView(context: Context) -> MusaicFMView {
        preview
    }

    func updateNSView(_ nsView: MusaicFMView, context: Context) {}

    static func dismantleNSView(_ nsView: MusaicFMView, coordinator: ()) {
        nsView.stopAnimation()
    }
}

private struct MusaicSourceOption: Identifiable {
    let id: Int
    let title: LocalizedStringResource

    static let lastfm: [Self] = [.init(id: 0, title: "Top albums"), .init(id: 1, title: "Albums by tag")]
    static let spotify: [Self] = [.init(id: 2, title: "Saved albums"), .init(id: 3, title: "New releases"), .init(id: 4, title: "Liked songs")]
    static let music: [Self] = [
        .init(id: 6, title: "All albums"), .init(id: 7, title: "Favourite albums"),
        .init(id: 8, title: "Favourite songs"), .init(id: 9, title: "Playlist"),
        .init(id: 10, title: "Recently added"), .init(id: 11, title: "Recently played")
    ]

    static func options(for service: Int) -> [Self] {
        switch service {
        case 2: spotify
        case 6: music
        default: lastfm
        }
    }
}

private struct MusaicSettingsInspector: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Artwork source").font(.caption).foregroundStyle(.secondary)
                Picker("Artwork source", selection: Binding(get: { model.mode }, set: model.selectMode)) {
                    ForEach(MusaicSourceOption.options(for: model.service)) { option in
                        Text(option.title).tag(option.id)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("musaic.source")
                .disabled(model.locked)
            }
            MusaicServiceDetails(model: model)
                .frame(minHeight: 118, alignment: .topLeading)
            MusaicRefreshControls(model: model)
            Divider().padding(.vertical, 2)
            MusaicAnimationControls(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MusaicServiceDetails: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.service {
            case 2:
                MusaicSpotifyDetails(connected: model.spotifyConnected, disconnect: model.disconnectSpotify)
            case 6:
                MusaicMusicDetails(model: model)
            default:
                MusaicLastfmDetails(model: model)
            }
        }
        .disabled(model.locked)
    }
}

private struct MusaicLastfmDetails: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.mode == 1 {
                Text("Tag").font(.caption).foregroundStyle(.secondary)
                TextField("e.g. jazz", text: $model.lastfmTag)
                    .accessibilityLabel("Last.fm tag")
                    .accessibilityIdentifier("musaic.lastfm.tag")
                    .onChange(of: model.lastfmTag) { _, _ in model.lastfmChanged() }
            } else {
                Text("Username").font(.caption).foregroundStyle(.secondary)
                TextField("Last.fm username", text: $model.lastfmUser)
                    .accessibilityLabel("Last.fm username")
                    .accessibilityIdentifier("musaic.lastfm.username")
                    .onChange(of: model.lastfmUser) { _, _ in model.lastfmChanged() }
                Picker("Period", selection: $model.lastfmPeriod) {
                    Text("All time").tag(0)
                    Text("Last 7 days").tag(1)
                    Text("Last month").tag(2)
                    Text("Last 3 months").tag(3)
                    Text("Last 6 months").tag(4)
                    Text("Last year").tag(5)
                }
                .onChange(of: model.lastfmPeriod) { _, _ in model.lastfmChanged() }
            }
            Button("API Key…", action: model.editLastfmKey)
        }
        .textFieldStyle(.roundedBorder)
    }
}

private struct MusaicSpotifyDetails: View {
    let connected: Bool
    let disconnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if connected { Text("Spotify is connected") }
            else { Text("Spotify is not connected") }
            if connected { Button("Disconnect", action: disconnect) }
            Text("Your saved albums, liked songs, or new releases.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MusaicMusicDetails: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.mode == 9 {
                Picker("Apple Music playlist", selection: Binding(get: { model.playlistID }, set: model.selectPlaylist)) {
                    Text("Choose a playlist…").tag("")
                    ForEach(model.playlists) { playlist in
                        Text(playlist.name).tag(playlist.id)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("musaic.music.playlist")
                .disabled(!model.hasPlaylistCatalog && model.playlists.isEmpty)
            }
            Picker("Album limit", selection: Binding(get: { model.albumLimit }, set: model.selectAlbumLimit)) {
                ForEach([100, 250, 500, 1000, 5000], id: \.self) { limit in
                    Text(limit, format: .number).tag(limit)
                }
                if ![100, 250, 500, 1000, 5000].contains(model.albumLimit) {
                    Text(model.albumLimit, format: .number).tag(model.albumLimit)
                }
            }
            Text("Artwork is read from the Music app on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MusaicRefreshControls: View {
    @Bindable var model: MusaicSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: model.refresh) {
                    if model.service == 2 && !model.spotifyConnected { Text("Connect Spotify") }
                    else { Text("Refresh Artwork") }
                }
                .disabled(model.locked || model.busy)
                .accessibilityIdentifier("musaic.refresh")
                Button("Cancel", action: model.cancel)
                    .disabled(model.authenticationInProgress || !model.busy)
                    .accessibilityIdentifier("musaic.cancel")
            }
            if model.busy {
                if model.progressTotal > 0 {
                    ProgressView(value: Double(model.progressCompleted), total: Double(model.progressTotal))
                        .accessibilityLabel("Artwork refresh progress")
                } else {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Refreshing artwork")
                }
            }
            Text(model.status)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MusaicAnimationControls: View {
    @Bindable var model: MusaicSettingsModel
    @State private var showingTransitions = false
    @State private var draftMask = 63

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Animation").font(.headline)
            MusaicIntegerSlider(label: "Rows", value: $model.rows, range: 2...8, changed: model.renderSettingsChanged)
            MusaicIntegerSlider(label: "Interval", value: $model.delay, range: 1...6, seconds: true, changed: model.renderSettingsChanged)
            MusaicChangeRangeControls(minimum: $model.changesMinimum, maximum: $model.changesMaximum, changed: model.renderSettingsChanged)
            Picker("Style", selection: Binding(get: { model.transitionMask }, set: model.updateTransitionMask)) {
                Text("Random mix").tag(63)
                ForEach(MusaicTransitionOption.all) { option in
                    Text(option.title).tag(option.id)
                }
                if !MusaicTransitionOption.standardMasks.contains(model.transitionMask) {
                    Text("Custom mix").tag(model.transitionMask)
                }
            }
            .accessibilityLabel("Artwork transition animations")
            .accessibilityIdentifier("musaic.transition")
            Button("Choose animations…") {
                draftMask = model.transitionMask
                showingTransitions = true
            }
        }
        .disabled(model.locked)
        .sheet(isPresented: $showingTransitions) {
            MusaicTransitionSheet(mask: $draftMask, cancel: { showingTransitions = false }) {
                model.updateTransitionMask(draftMask)
                showingTransitions = false
            }
        }
    }
}

private struct MusaicIntegerSlider: View {
    let label: LocalizedStringKey
    @Binding var value: Int
    let range: ClosedRange<Int>
    var seconds = false
    let changed: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0); changed() }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
                .accessibilityLabel(label)
            if seconds { Text("\(value) s").monospacedDigit().frame(minWidth: 35, alignment: .trailing) }
            else { Text(value, format: .number).monospacedDigit().frame(minWidth: 35, alignment: .trailing) }
        }
    }
}

private struct MusaicChangeRangeControls: View {
    @Binding var minimum: Int
    @Binding var maximum: Int
    let changed: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Changes").frame(width: 60, alignment: .leading)
            Stepper(value: Binding(get: { minimum }, set: { minimum = $0; if minimum > maximum { maximum = minimum }; changed() }), in: 1...50) {
                Text(minimum, format: .number).monospacedDigit()
            }
            .accessibilityLabel("Minimum artwork changes per interval")
            Text("to").foregroundStyle(.secondary)
            Stepper(value: Binding(get: { maximum }, set: { maximum = $0; if maximum < minimum { minimum = maximum }; changed() }), in: 1...50) {
                Text(maximum, format: .number).monospacedDigit()
            }
            .accessibilityLabel("Maximum artwork changes per interval")
        }
    }
}

private struct MusaicTransitionOption: Identifiable {
    let id: Int
    let title: LocalizedStringResource
    static let all: [Self] = [
        .init(id: 1, title: "Crossfade"), .init(id: 2, title: "Flip"), .init(id: 4, title: "Slide left"),
        .init(id: 8, title: "Slide right"), .init(id: 16, title: "Slide up"), .init(id: 32, title: "Slide down")
    ]
    static let standardMasks: Set<Int> = [63, 1, 2, 4, 8, 16, 32]
}

private struct MusaicTransitionSheet: View {
    @Binding var mask: Int
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose animations").font(.headline)
            Text("Randomly choose from these transitions for each changing tile.")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(MusaicTransitionOption.all) { option in
                Toggle(isOn: Binding(get: { mask & option.id != 0 }, set: { enabled in
                    mask = enabled ? mask | option.id : mask & ~option.id
                })) { Text(option.title) }
                .toggleStyle(.checkbox)
            }
            Text("Select at least one animation.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction).disabled(mask & 63 == 0)
            }
        }
        .padding(24)
        .frame(width: 370)
    }
}

private struct MusaicSettingsFooter: View {
    let saving: Bool
    let canSave: Bool
    let save: () -> Void

    var body: some View {
        HStack {
            Text("Save to apply your choices to the screensaver.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(action: save) {
                if saving { Text("Saving…") } else { Text("Save Settings") }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
            .accessibilityIdentifier("musaic.save")
        }
    }
}
