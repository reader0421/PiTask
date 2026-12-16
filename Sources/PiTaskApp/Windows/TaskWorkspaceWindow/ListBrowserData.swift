import PiTaskCore
import SwiftUI

/// Each visible browser owns only its selected rows. SwiftUI cancels an obsolete
/// refresh on navigation, and a late database read cannot replace newer rows.
struct ListBrowserData {
    struct Request: Equatable {
        let listID: Int64
        let generation: UInt
        var history = false
    }

    var listID: Int64?
    var rows: [ListRecordItem] = []
    var revisions: [ListRevisionRecord] = []

    static func load(_ request: Request, from store: ListStore) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let items = try store.listItems(listId: request.listID)
            let history = request.history ? try store.listRevisions(listId: request.listID) : []
            return Self(listID: request.listID, rows: items, revisions: history)
        }.value
    }
}

extension View {
    func loadList(_ request: ListBrowserData.Request, data: Binding<ListBrowserData>, state: PiTaskAppState) -> some View {
        task(id: request) {
            do {
                let result = try await ListBrowserData.load(request, from: state.env.lists)
                if !Task.isCancelled { data.wrappedValue = result }
            } catch {
                if !Task.isCancelled { state.errorBanner = error.localizedDescription }
            }
        }
    }
}
