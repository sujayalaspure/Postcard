// Automatic place cover selection and persistence, kept separate from manual covers.

import Foundation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

extension AppModel {
    /// Picks cover photos for places without a manual or dismissed cover, and upgrades heuristic
    /// auto-covers once visual-index scores are available.
    public func startAutoPlaceCoversIfEnabled(forceRefresh: Bool = false) {
        guard settings.autoPlaceCovers, !isScanning, let store else { return }
        if forceRefresh {
            autoCoverTask?.cancel()
        } else if autoCoverTask != nil {
            return
        }

        let placesSnapshot = places
        let annotationsSnapshot = placeAnnotations
        let targetPlaceIDs = placesSnapshot.compactMap { place -> Int64? in
            guard let ann = annotationsSnapshot[place.id] else { return place.id }
            switch ann.coverSource {
            case .manual, .dismissed:
                return nil
            case .auto:
                return (ann.coverIsVisual == true) ? nil : place.id
            case nil:
                return place.id
            }
        }
        guard !targetPlaceIDs.isEmpty else { return }

        let existingAutoIDs = Set(placesSnapshot.compactMap { place -> Int64? in
            annotationsSnapshot[place.id]?.coverSource == .auto ? place.id : nil
        })

        isPickingPlaceCovers = true
        autoCoverTask = Task { [weak self] in
            defer {
                self?.autoCoverTask = nil
                self?.isPickingPlaceCovers = false
            }
            guard let self else { return }

            let model: ClipModel? = self.settings.visualSearchEnabled ? await self.loadClipModel() : nil
            if Task.isCancelled { return }

            var prompts = self.autoCoverPrompts
            if prompts == nil, let model {
                prompts = await Task.detached(priority: .utility) {
                    try? PlaceCoverPicker.Prompts.make(using: model)
                }.value
                self.autoCoverPrompts = prompts
            }
            if Task.isCancelled { return }

            let modelID: String? = model?.files.modelID ?? (self.settings.visualSearchEnabled
                ? ClipModelFiles(directory: URL(fileURLWithPath: "/"), variant: ClipModelFiles.defaultVariant).modelID
                : nil)

            let picks = await Task.detached(priority: .utility) { () -> [Int64: PlaceCoverPick] in
                (try? PlaceCoverPicker.pickCovers(
                    for: targetPlaceIDs,
                    store: store,
                    modelID: modelID,
                    prompts: prompts
                )) ?? [:]
            }.value

            guard !Task.isCancelled, self.settings.autoPlaceCovers else { return }
            self.applyAutoPlaceCovers(picks, existingAutoIDs: existingAutoIDs)
        }
    }

    public func cancelAutoPlaceCovers() {
        autoCoverTask?.cancel()
    }

    /// Re-picks all automatic covers (and previously dismissed places), keeping manual covers untouched.
    public func refreshAutoPlaceCovers() {
        guard settings.autoPlaceCovers, !isScanning else { return }
        autoCoverTask?.cancel()
        stripPlaceCovers(includingDismissed: true)
        startAutoPlaceCoversIfEnabled(forceRefresh: true)
    }

    func autoPlaceCoversSettingChanged(enabled: Bool) {
        if enabled {
            startAutoPlaceCoversIfEnabled()
        } else {
            autoCoverTask?.cancel()
            stripPlaceCovers(includingDismissed: false)
        }
    }

    func applyAutoPlaceCovers(_ picks: [Int64: PlaceCoverPick], existingAutoIDs: Set<Int64>) {
        guard !picks.isEmpty else { return }
        let byPlaceID = Dictionary(uniqueKeysWithValues: places.map { ($0.id, $0) })
        var changed = false

        for (placeID, pick) in picks {
            guard let place = byPlaceID[placeID] else { continue }
            if existingAutoIDs.contains(placeID), !pick.isVisual { continue }

            let existingIdx = placeAnnotationIndex[placeID].flatMap {
                savedPlaceAnnotations.indices.contains($0) ? $0 : nil
            }
            if let i = existingIdx {
                let current = savedPlaceAnnotations[i]
                if current.coverSource == .manual || current.coverSource == .dismissed { continue }
                if current.coverSource == .auto && current.coverIsVisual == true { continue }
                if current.coverPath == pick.path && current.coverIsVisual == pick.isVisual { continue }
                savedPlaceAnnotations[i].clusterID = place.clusterID
                savedPlaceAnnotations[i].month = place.month
                savedPlaceAnnotations[i].latitude = place.latitude
                savedPlaceAnnotations[i].longitude = place.longitude
                savedPlaceAnnotations[i].coverPath = pick.path
                savedPlaceAnnotations[i].coverSource = .auto
                savedPlaceAnnotations[i].coverIsVisual = pick.isVisual
                changed = true
            } else {
                savedPlaceAnnotations.append(PlaceAnnotation(
                    clusterID: place.clusterID,
                    month: place.month,
                    latitude: place.latitude,
                    longitude: place.longitude,
                    coverPath: pick.path,
                    coverSource: .auto,
                    coverIsVisual: pick.isVisual
                ))
                changed = true
            }
        }

        if changed {
            persist(savedPlaceAnnotations, key: PlaceAnnotation.settingsKey)
            matchPlaceAnnotations()
        }
    }

    func stripPlaceCovers(includingDismissed: Bool) {
        var changed = false
        for i in savedPlaceAnnotations.indices {
            let source = savedPlaceAnnotations[i].coverSource
            if source == .auto || (includingDismissed && source == .dismissed) {
                savedPlaceAnnotations[i].coverPath = nil
                savedPlaceAnnotations[i].coverSource = nil
                savedPlaceAnnotations[i].coverIsVisual = nil
                changed = true
            }
        }
        guard changed else { return }
        savedPlaceAnnotations.removeAll { $0.isEmpty }
        persist(savedPlaceAnnotations, key: PlaceAnnotation.settingsKey)
        matchPlaceAnnotations()
    }
}
