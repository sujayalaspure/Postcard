// Aspect ratios for the justified-row library grid.

import Foundation
import TLELibrary
import TLEModels
import TLEStore

public extension Notification.Name {
    /// Posted while the aspect backfill writes new ratios so the grid can re-lay out in place.
    static let postcardAspectsDidUpdate = Notification.Name("PostcardAspectsDidUpdate")
}

@MainActor private var aspectBackfillTask: Task<Void, Never>?

extension AppModel {
    /// Aspect ratio of every item in grid order (0 = unknown).
    public func loadAspects(filter: MediaGridFilter, sort: MediaGridSort) async -> [Float] {
        guard let store else { return [] }
        return await Task.detached(priority: .userInitiated) {
            (try? store.mediaAspects(filter: filter, sort: sort)) ?? []
        }.value
    }

    /// Reads missing dimensions in the background (once per launch) and tells the grid to re-lay out.
    public func startAspectBackfillIfNeeded() {
        guard aspectBackfillTask == nil, let store else { return }
        aspectBackfillTask = Task.detached(priority: .utility) {
            await AspectBackfill.run(store: store) { _ in
                NotificationCenter.default.post(name: .postcardAspectsDidUpdate, object: nil)
            }
        }
    }
}
