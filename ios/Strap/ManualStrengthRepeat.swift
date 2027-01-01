import Foundation

/// A temporary, user-selected starting point from one existing manual strength
/// log. Legacy names remain the user's own free-form text, not a sport or muscle
/// classification. This model never reads or writes a store.
enum ManualStrengthRepeat {
    static let maxTemplates = 12
    static let maxSetsPerTemplate = 30
    static let maxTemplateLabelBytes = 512
    static let maxLineageDepth = 32
    static let maxLineageRecords = 20_000
    static let maxLineageIDReferences = 200_000

    struct Template: Identifiable, Equatable {
        /// The original record identity is for selection only, never saving.
        let id: UUID
        let dateKey: String
        let kind: ActivityKind
        let name: String
        let sets: [WorkSet]

        var summary: String {
            guard let totals = ManualSetTotals.calculate(sets) else { return "Set totals unavailable" }
            return "\(sets.count) sets · \(totals.summary)"
        }
    }

    /// Only editable inputs are copied into a new unsaved draft. Duration,
    /// date, notes, revision ancestry and measured data have no fields here.
    struct Draft: Equatable {
        let id: UUID
        let kind: ActivityKind
        let name: String
        let sets: [WorkSet]
    }

    static func templates(from activities: [ManualActivity]) -> [Template] {
        guard let census = identityCensus(activities) else { return [] }
        func precedes(_ left: Template, _ right: Template) -> Bool {
            if left.dateKey != right.dateKey { return left.dateKey > right.dateKey }
            return left.id.uuidString < right.id.uuidString
        }
        // Keep only a bounded recent list; never assemble a duplicate archive
        // of all strength sets while the user is editing a form.
        var recent: [Template] = []
        recent.reserveCapacity(maxTemplates)
        for activity in activities where !census.duplicateActivityIDs.contains(activity.id) {
            guard let candidate = template(from: activity) else { continue }
            if recent.count == maxTemplates, let last = recent.last, !precedes(candidate, last) { continue }
            let index = recent.firstIndex { precedes(candidate, $0) } ?? recent.count
            recent.insert(candidate, at: index)
            if recent.count > maxTemplates { recent.removeLast() }
        }
        return recent
    }

    private struct IdentityCensus {
        let reservedIDs: Set<UUID>
        let duplicateActivityIDs: Set<UUID>
    }

    /// The existing merge archive retains original records recursively. A new
    /// activity ID colliding with one of those hidden originals can prevent
    /// a later undo, even when the active store has no row with that ID.
    /// Only census identity fields; do not flatten, clone or mutate payloads.
    private static func identityCensus(_ activities: [ManualActivity]) -> IdentityCensus? {
        guard activities.count <= maxLineageRecords else { return nil }
        var reserved = Set<UUID>()
        var visitedActivities = Set<UUID>()
        var duplicated = Set<UUID>()
        var ancestorPath = Set<UUID>()
        var recordCount = 0
        var idReferenceCount = 0

        func visit(_ activity: ManualActivity, depth: Int) -> Bool {
            // Value-typed lineage cannot form a reference cycle, but an
            // activity identity repeated on its own ancestry is malformed.
            // Bounds limit recursion and work even on decoded legacy data.
            guard depth <= maxLineageDepth, recordCount < maxLineageRecords,
                  idReferenceCount < maxLineageIDReferences,
                  ancestorPath.insert(activity.id).inserted else { return false }
            defer { ancestorPath.remove(activity.id) }
            recordCount += 1
            idReferenceCount += 1
            reserved.insert(activity.id)
            if !visitedActivities.insert(activity.id).inserted { duplicated.insert(activity.id) }

            guard activity.sets.count <= maxLineageIDReferences - idReferenceCount else { return false }
            idReferenceCount += activity.sets.count
            for set in activity.sets { reserved.insert(set.id) }
            // A legitimate merged parent can contain copies of its original
            // set IDs. Reserve them all; do not reject those duplicates.
            if let originals = activity.mergedFrom {
                guard originals.count <= maxLineageRecords - recordCount else { return false }
                for original in originals {
                    guard visit(original, depth: depth + 1) else { return false }
                }
            }
            return true
        }

        for activity in activities {
            guard visit(activity, depth: 0) else { return nil }
        }
        return IdentityCensus(reservedIDs: reserved, duplicateActivityIDs: duplicated)
    }

    private static func template(from activity: ManualActivity) -> Template? {
        guard activity.kind.usesSets,
              activity.mergedFrom == nil,                 // can mix different exercises
              activity.name.utf8.count <= maxTemplateLabelBytes,
              !activity.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              validDayKey(activity.dateKey),
              (1...600).contains(activity.minutes),
              (1...maxSetsPerTemplate).contains(activity.sets.count),
              Set(activity.sets.map(\.id)).count == activity.sets.count,
              activity.sets.allSatisfy({ (1...100).contains($0.reps) }),
              ManualSetTotals.calculate(activity.sets) != nil else { return nil }
        return Template(id: activity.id, dateKey: activity.dateKey, kind: activity.kind,
                        name: activity.name, sets: activity.sets)
    }

    /// Calendar validation is for sorting and displaying the original date
    /// only. It does not assign a date to the new log or migrate old entries.
    private static func validDayKey(_ value: String) -> Bool {
        guard value.utf8.count == 10 else { return false }
        let bytes = Array(value.utf8)
        guard bytes[4] == 45, bytes[7] == 45 else { return false }
        let positions = [0, 1, 2, 3, 5, 6, 8, 9]
        guard positions.allSatisfy({ (UInt8(48)...UInt8(57)).contains(bytes[$0]) }) else { return false }
        func number(_ range: Range<Int>) -> Int {
            range.reduce(0) { $0 * 10 + Int(bytes[$1]) - 48 }
        }
        let year = number(0..<4), month = number(5..<7), day = number(8..<10)
        guard year > 0, (1...12).contains(month), (1...31).contains(day) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return false }
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return components.year == year && components.month == month && components.day == day
    }

    /// Explicit confirmation precedes all UUID allocation. Revalidate the
    /// selected record against current history so a removed/edited/ambiguous
    /// source cannot unexpectedly become a different exercise template.
    ///
    /// IDs are independent from the selected source, existing saved records
    /// and the in-progress form. Exhausting bounded retries fails closed.
    static func confirmedDraft(
        from selected: Template, confirmed: Bool, activities: [ManualActivity],
        excluding currentDraftIDs: Set<UUID> = [], makeID: () -> UUID = UUID.init
    ) -> Draft? {
        guard confirmed, let census = identityCensus(activities),
              !census.duplicateActivityIDs.contains(selected.id) else { return nil }
        let matches = activities.filter { $0.id == selected.id }
        guard matches.count == 1, let current = matches.first,
              let verified = template(from: current), verified == selected else { return nil }

        var reserved = census.reservedIDs.union(currentDraftIDs)
        func uniqueID() -> UUID? {
            for _ in 0..<8 {
                let candidate = makeID()
                if reserved.insert(candidate).inserted { return candidate }
            }
            return nil
        }
        guard let draftID = uniqueID() else { return nil }
        var freshSets: [WorkSet] = []
        freshSets.reserveCapacity(selected.sets.count)
        for set in selected.sets {
            guard let id = uniqueID() else { return nil }
            freshSets.append(WorkSet(id: id, reps: set.reps, loadKG: set.loadKG))
        }
        return Draft(id: draftID, kind: selected.kind, name: selected.name, sets: freshSets)
    }
}
