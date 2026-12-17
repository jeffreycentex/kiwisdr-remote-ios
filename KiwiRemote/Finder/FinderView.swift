import KiwiRemoteCore
import MapKit
import SwiftUI

/// "Find a receiver": the public Kiwi list, filtered and sorted by distance
/// from the user's location, a typed place, a Maidenhead grid or "lat, lon".
struct FinderView: View {
    let service: ReceiverListService

    @Environment(RadioController.self) private var radio
    @Environment(\.dismiss) private var dismiss

    private enum DisplayMode: Hashable {
        case list, map
    }

    /// Markers on the map (nearest first, at most `maxMapPins`).
    private struct MapPin: Identifiable {
        let id: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let isFull: Bool
    }

    private static let maxMapPins = 200

    @State private var searchText = ""
    @State private var origin: GeoPoint?
    @State private var originLabel: String?
    @State private var freeChannelsOnly = false
    @State private var minimumSNR = 0
    @State private var coversCurrentFrequency = false
    @State private var showsFilters = false
    @State private var displayMode: DisplayMode = .list
    @State private var selected: RankedReceiver?
    @State private var isLocating = false
    @State private var isSearchingPlace = false
    @State private var originError: String?
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var mapSelection: String?
    @State private var pendingFavorite: FavoriteReceiver?

    // MARK: Query

    /// A grid square or "lat, lon" typed into the search field.
    private var typedPoint: GeoPoint? { Self.point(from: searchText) }

    private var effectiveOrigin: GeoPoint? { typedPoint ?? origin }

    private var effectiveOriginLabel: String? {
        if typedPoint != nil {
            return searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return origin == nil ? nil : originLabel
    }

    private var query: ReceiverQuery {
        ReceiverQuery(
            origin: effectiveOrigin,
            text: typedPoint == nil ? searchText.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            freeChannelsOnly: freeChannelsOnly,
            minimumSNR: minimumSNR,
            frequencyKHz: coversCurrentFrequency ? radio.frequencyKHz : nil
        )
    }

    // MARK: Body

    var body: some View {
        let ranked = ReceiverDirectory.rank(service.receivers, query: query)

        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $displayMode) {
                    Text("List").tag(DisplayMode.list)
                    Text("Map").tag(DisplayMode.map)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch displayMode {
                case .list:
                    listView(ranked)
                case .map:
                    mapView(ranked)
                }
            }
            .navigationTitle("Find a Receiver")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Name, place, grid or lat, lon")
            .autocorrectionDisabled()
            .onSubmit(of: .search) {
                if typedPoint == nil, ranked.isEmpty {
                    Task { await searchPlace() }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await findMe() }
                    } label: {
                        if isLocating {
                            ProgressView()
                        } else {
                            Label("Near me", systemImage: "location")
                        }
                    }
                    .disabled(isLocating)
                }
            }
            .task {
                await service.load()
            }
            .onChange(of: effectiveOrigin) { _, newOrigin in
                guard let newOrigin else { return }
                mapPosition = .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: newOrigin.latitude, longitude: newOrigin.longitude),
                    latitudinalMeters: 2_000_000,
                    longitudinalMeters: 2_000_000
                ))
            }
            .sheet(item: $selected) { item in
                ReceiverDetailView(ranked: item) {
                    selected = nil
                    dismiss()
                }
            }
            .alert(
                "Stop recording and switch?",
                isPresented: Binding(
                    get: { pendingFavorite != nil },
                    set: { if !$0 { pendingFavorite = nil } }
                ),
                presenting: pendingFavorite
            ) { favorite in
                Button("Switch") {
                    pendingFavorite = nil
                    Task { await radio.connect(favorite: favorite) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {
                    pendingFavorite = nil
                }
            } message: { favorite in
                Text("Your current recording will be saved before connecting to \(favorite.name).")
            }
        }
    }

    // MARK: List

    private func listView(_ ranked: [RankedReceiver]) -> some View {
        List {
            statusSection

            Section {
                DisclosureGroup("Filters", isExpanded: $showsFilters) {
                    Toggle("Free channels only", isOn: $freeChannelsOnly)
                    Toggle("Covers \(FrequencyText.shortKHz(radio.frequencyKHz)) kHz", isOn: $coversCurrentFrequency)
                    Stepper(value: $minimumSNR, in: 0...40, step: 5) {
                        Text(minimumSNR == 0 ? "Any SNR" : "SNR at least \(minimumSNR) dB")
                    }
                }
            } footer: {
                if !freeChannelsOnly {
                    Text("Full receivers are listed too: many pass new listeners on to another Kiwi (busy rollover).")
                }
            }

            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, typedPoint == nil {
                Section {
                    Button {
                        Task { await searchPlace() }
                    } label: {
                        HStack {
                            Label("Search place “\(trimmed)”", systemImage: "mappin.and.ellipse")
                            if isSearchingPlace {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isSearchingPlace)
                } footer: {
                    Text("Sorts receivers by distance from that place.")
                }
            }

            if trimmed.isEmpty {
                favoritesSection
            }

            Section {
                ForEach(ranked) { item in
                    Button {
                        selected = item
                    } label: {
                        ReceiverRow(ranked: item, isFavorite: radio.isFavorite(id: item.id))
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(service.receivers.isEmpty ? "Receivers" : "\(ranked.count) of \(service.receivers.count) receivers")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await service.load(force: true)
        }
        .overlay {
            if service.receivers.isEmpty && service.isLoading {
                ProgressView("Loading receivers…")
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        Section {
            if let label = effectiveOriginLabel {
                HStack {
                    Label("Distances from \(label)", systemImage: "location.circle")
                        .font(.subheadline)
                    Spacer()
                    if typedPoint == nil {
                        Button("Clear") {
                            origin = nil
                            originLabel = nil
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                    }
                }
            }
            if let originError {
                Text(originError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let error = service.errorMessage {
                HStack {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Retry") {
                        Task { await service.load(force: true) }
                    }
                    .buttonStyle(.borderless)
                    .disabled(service.isLoading)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if let generated = service.generatedAt {
                    Text("List generated \(generated)")
                }
                if let fetched = service.lastFetched {
                    Text("Downloaded \(fetched.formatted(.relative(presentation: .named)))")
                }
                Text("Source: rx.linkfanel.net (volunteer mirror of kiwisdr.com)")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var favoritesSection: some View {
        Section {
            ForEach(radio.favorites) { favorite in
                Button {
                    if radio.isRecording {
                        pendingFavorite = favorite
                    } else {
                        Task { await radio.connect(favorite: favorite) }
                        dismiss()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(favorite.name)
                            .font(.subheadline.weight(.semibold))
                        Text(favorite.address)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                let ids = offsets.map { radio.favorites[$0].id }
                for id in ids {
                    radio.removeFavorite(id: id)
                }
            }
            let trimmedAddress = radio.address.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAddress.isEmpty, !radio.isFavorite(id: radio.currentAddressFavoriteID),
               !radio.favorites.contains(where: { $0.address == trimmedAddress }) {
                Button {
                    radio.addCurrentAddressToFavorites()
                } label: {
                    Label("Add current address (\(trimmedAddress))", systemImage: "star")
                }
            }
        } header: {
            Text("Favorites")
        } footer: {
            if radio.favorites.isEmpty {
                Text("Open a receiver and tap Add to favorites.")
            }
        }
    }

    // MARK: Map

    private func mapView(_ ranked: [RankedReceiver]) -> some View {
        let pins = Self.mapPins(ranked)
        let originCoordinate = effectiveOrigin.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }

        return Map(position: $mapPosition, selection: $mapSelection) {
            ForEach(pins) { pin in
                Marker(pin.name, systemImage: "antenna.radiowaves.left.and.right", coordinate: pin.coordinate)
                    .tint(pin.isFull ? Color.orange : Color.green)
                    .tag(pin.id)
            }
            if let originCoordinate {
                Marker(effectiveOriginLabel ?? "Origin", systemImage: "location.fill", coordinate: originCoordinate)
                    .tint(Color.blue)
            }
        }
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onChange(of: mapSelection) { _, id in
            guard let id else { return }
            if let item = ranked.first(where: { $0.id == id }) {
                selected = item
            }
            mapSelection = nil
        }
        .overlay(alignment: .bottom) {
            if ranked.count > pins.count {
                Text("Showing the \(pins.count) \(effectiveOrigin == nil ? "best-ranked" : "nearest") of \(ranked.count)")
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
    }

    private static func mapPins(_ ranked: [RankedReceiver]) -> [MapPin] {
        var pins: [MapPin] = []
        pins.reserveCapacity(maxMapPins)
        for item in ranked {
            guard let location = item.receiver.location else { continue }
            pins.append(MapPin(
                id: item.id,
                name: item.receiver.name,
                coordinate: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
                isFull: item.receiver.isFull
            ))
            if pins.count >= maxMapPins { break }
        }
        return pins
    }

    // MARK: Origin

    /// "29.67, -98.12" or a Maidenhead square of 4, 6 or 8 characters.
    /// (Two-character fields are not auto-detected: they look like words.)
    static func point(from text: String) -> GeoPoint? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let point = Geo.point(latLon: trimmed) {
            return point
        }
        let isGridShaped = [4, 6, 8].contains(trimmed.count)
            && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if isGridShaped, let point = Geo.point(maidenhead: trimmed) {
            return point
        }
        return nil
    }

    private func findMe() async {
        isLocating = true
        defer { isLocating = false }
        originError = nil
        do {
            let point = try await service.locator.currentLocation()
            origin = point
            originLabel = "your location"
            searchText = ""
        } catch let error as LocationError {
            originError = error.message
        } catch {
            originError = LocationError.failed(error.localizedDescription).message
        }
    }

    private func searchPlace() async {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearchingPlace else { return }
        isSearchingPlace = true
        defer { isSearchingPlace = false }
        originError = nil
        do {
            let place = try await service.placeSearch.find(text)
            origin = place.point
            originLabel = place.name
            searchText = ""
        } catch let error as PlaceSearchError {
            originError = error.message
        } catch {
            originError = PlaceSearchError.failed(error.localizedDescription).message
        }
    }
}
