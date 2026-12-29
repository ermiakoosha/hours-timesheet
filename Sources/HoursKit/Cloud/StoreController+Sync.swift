import Foundation

/// The store's half of syncing: what is waiting to go, taking in what arrived,
/// and ticking off what the server confirmed. No network here.
extension StoreController {

    // MARK: Out

    var hasUnsentChanges: Bool {
        store.settings.needsPush
            || !store.stoppedClocks.isEmpty || !store.deletedJobs.isEmpty
            || store.activeClocks.contains(where: \.needsPush)
            || store.jobs.contains(where: \.needsPush)
            || store.days.contains(where: \.needsPush)
            || store.periods.contains(where: \.needsPush)
    }

    /// Everything the server has not got yet. A finished session puts both its
    /// day and its stopped clock in here, so they travel in one request and
    /// can never arrive one without the other.
    func unsentRows() -> [CloudSync.Row] {
        var rows: [CloudSync.Row] = []
        if store.settings.needsPush { rows.append(CloudSync.row(from: store.settings)) }
        rows += store.jobs.filter(\.needsPush).map { CloudSync.row(from: $0) }
        rows += store.deletedJobs.map {
            CloudSync.Row(kind: .job, id: $0.jobID.uuidString, body: .empty, deletedAt: $0.at, localStamp: $0.at)
        }
        rows += store.days.filter(\.needsPush).map { CloudSync.row(from: $0) }
        rows += store.periods.filter(\.needsPush).map { CloudSync.row(from: $0) }
        rows += store.activeClocks.filter(\.needsPush).map { CloudSync.row(from: $0) }
        rows += store.stoppedClocks.map {
            CloudSync.Row(kind: .clock, id: $0.jobID.uuidString, body: .empty, deletedAt: $0.at, localStamp: $0.at)
        }
        return rows
    }

    /// Ticks off what the server now holds. Anything edited again while the
    /// request was in the air has a newer stamp, so it stays queued.
    func confirmSent(_ sent: [CloudSync.Row], saved: [CloudSync.Row]) {
        let stamps = Dictionary(saved.map { ($0.key, $0.updatedAt) }, uniquingKeysWith: { _, b in b })
        mutate { s in
            var dayAt: [String: Int] = [:]
            for (i, d) in s.days.enumerated() where d.needsPush { dayAt[CloudSync.dayID(d.jobID, d.date)] = i }

            for row in sent {
                guard let at = stamps[row.key] else { continue }
                switch row.kind {
                case .person:
                    if s.settings.updatedAt == row.localStamp {
                        s.settings.needsPush = false; s.settings.updatedAt = at
                    }
                case .job where row.isDeleted:
                    s.deletedJobs.removeAll { $0.jobID.uuidString == row.id && $0.at == row.localStamp }
                case .job:
                    if let i = s.jobs.firstIndex(where: { $0.id.uuidString == row.id }),
                       s.jobs[i].updatedAt == row.localStamp {
                        s.jobs[i].needsPush = false; s.jobs[i].updatedAt = at
                    }
                case .day:
                    if let i = dayAt[row.id], s.days[i].updatedAt == row.localStamp {
                        s.days[i].needsPush = false; s.days[i].updatedAt = at
                    }
                case .period:
                    if let i = s.periods.firstIndex(where: { CloudSync.dayID($0.jobID, $0.startDate) == row.id }),
                       s.periods[i].updatedAt == row.localStamp {
                        s.periods[i].needsPush = false; s.periods[i].updatedAt = at
                    }
                case .clock where row.isDeleted:
                    s.stoppedClocks.removeAll { $0.jobID.uuidString == row.id && $0.at == row.localStamp }
                case .clock:
                    if let i = s.activeClocks.firstIndex(where: { $0.jobID.uuidString == row.id }),
                       s.activeClocks[i].updatedAt == row.localStamp {
                        s.activeClocks[i].needsPush = false; s.activeClocks[i].updatedAt = at
                    }
                }
            }
        }
    }

    // MARK: In

    /// Takes in rows from the server. Anything edited here and not yet sent is
    /// left alone; everything else becomes what the server says.
    ///
    /// `complete` means `rows` is the whole account rather than just what is
    /// new. Only then does "the server does not have this" mean anything — and
    /// what it means is *send it*, never *delete it*.
    @discardableResult
    func applyRemote(_ rows: [CloudSync.Row], complete: Bool, accountID: String) -> Int {
        let calendar = Calendar.current
        var s = store
        var changed = 0
        let live = rows.filter { !$0.isDeleted }

        // --- People moving over from the old sync ----------------------------
        // The old tables knew one unnamed employer. The migration gives it the
        // account's own id; that is the first job on this Mac, so take the id
        // rather than ending up with the same employer twice.
        let remoteJobIDs = Set(live.filter { $0.kind == .job }.compactMap { UUID(uuidString: $0.id) })
        if let legacy = UUID(uuidString: accountID), remoteJobIDs.contains(legacy),
           !s.jobs.contains(where: { $0.id == legacy }),
           let first = s.jobs.first, !remoteJobIDs.contains(first.id) {
            let old = first.id
            s.jobs[0].id = legacy
            for i in s.days.indices where s.days[i].jobID == old { s.days[i].jobID = legacy }
            for i in s.periods.indices where s.periods[i].jobID == old { s.periods[i].jobID = legacy }
            for i in s.activeClocks.indices where s.activeClocks[i].jobID == old { s.activeClocks[i].jobID = legacy }
            for i in s.stoppedClocks.indices where s.stoppedClocks[i].jobID == old { s.stoppedClocks[i].jobID = legacy }
            if s.selectedJobID == old { s.selectedJobID = legacy }
            changed += 1
        }

        // --- You -------------------------------------------------------------
        for row in live where row.kind == .person && !s.settings.needsPush {
            guard case .person(let d) = row.body else { continue }
            let name = d.yourName ?? s.settings.yourName
            let stat = d.menuBarStat.flatMap(MenuBarStat.init(rawValue:)) ?? s.settings.menuBarStat
            if name != s.settings.yourName || stat != s.settings.menuBarStat { changed += 1 }
            s.settings.yourName = name; s.settings.menuBarStat = stat
            s.settings.updatedAt = row.updatedAt
        }

        // --- Employers, before anything that belongs to one ------------------
        for row in rows where row.kind == .job {
            guard let id = UUID(uuidString: row.id) else { continue }
            let i = s.jobs.firstIndex { $0.id == id }
            if row.isDeleted {
                guard let i, s.jobs.count > 1, !s.jobs[i].needsPush else { continue }
                // Only an empty employer can be deleted. If this Mac has hours
                // for it, the hours win and it goes back up.
                if s.days.contains(where: { $0.jobID == id && !$0.isDeleted && $0.hasAnyData })
                    || s.activeClocks.contains(where: { $0.jobID == id }) {
                    s.jobs[i].needsPush = true; s.jobs[i].updatedAt = Date()
                } else {
                    s.jobs.remove(at: i)
                    s.days.removeAll { $0.jobID == id }
                    s.periods.removeAll { $0.jobID == id }
                }
                changed += 1
                continue
            }
            if s.deletedJobs.contains(where: { $0.jobID == id }) { continue }
            if let i, s.jobs[i].needsPush { continue }
            guard let incoming = CloudSync.job(from: row, onto: i.map { s.jobs[$0] }) else { continue }
            if let i {
                if !incoming.contentEquals(s.jobs[i]) { changed += 1 }
                s.jobs[i] = incoming
            } else {
                s.jobs.append(incoming); changed += 1
            }
        }
        // A fresh install starts with one untouched placeholder employer. Once
        // the real ones have arrived it is only clutter.
        if complete, !remoteJobIDs.isEmpty {
            s.jobs.removeAll { j in
                !remoteJobIDs.contains(j.id) && !j.needsPush && j.updatedAt == .distantPast
                    && !s.days.contains { $0.jobID == j.id } && !s.activeClocks.contains { $0.jobID == j.id }
            }
        }
        s.jobs.sort { $0.sortIndex < $1.sortIndex }
        let known = Set(s.jobs.map(\.id))
        if s.selectedJobID.map({ !known.contains($0) }) ?? true { s.selectedJobID = s.jobs.first?.id }

        // --- Days ------------------------------------------------------------
        var dayAt: [String: Int] = [:]
        for (i, d) in s.days.enumerated() { dayAt[CloudSync.dayID(d.jobID, d.date)] = i }
        for row in rows where row.kind == .day {
            guard let incoming = CloudSync.day(from: row, calendar: calendar),
                  known.contains(incoming.jobID) else { continue }
            if let i = dayAt[row.id] {
                if s.days[i].needsPush { continue }
                if !incoming.contentEquals(s.days[i]) { changed += 1 }
                s.days[i] = incoming
            } else {
                dayAt[row.id] = s.days.count
                s.days.append(incoming)
                if !incoming.isDeleted { changed += 1 }
            }
        }
        s.days.sort { $0.date < $1.date }

        // --- Sent stamps -----------------------------------------------------
        for row in live where row.kind == .period {
            guard case .period(let d) = row.body,
                  let key = CloudSync.splitDayID(row.id, calendar: calendar),
                  known.contains(key.jobID) else { continue }
            let sent = d.sentAt.flatMap(CloudSync.timestamp(from:))
            let exported = d.lastExportedAt.flatMap(CloudSync.timestamp(from:))
            if let i = s.periods.firstIndex(where: { CloudSync.dayID($0.jobID, $0.startDate) == row.id }) {
                if s.periods[i].needsPush { continue }
                if s.periods[i].sentAt != sent || s.periods[i].lastExportedAt != exported { changed += 1 }
                s.periods[i].sentAt = sent; s.periods[i].lastExportedAt = exported
                s.periods[i].updatedAt = row.updatedAt
            } else {
                s.periods.append(PeriodRecord(jobID: key.jobID, startDate: key.date,
                                              lastExportedAt: exported, sentAt: sent,
                                              updatedAt: row.updatedAt, needsPush: false))
                changed += 1
            }
        }

        // --- Running clocks --------------------------------------------------
        // A clock ends only when a row says it ended. An absent row never stops
        // one: that mistake cost a real running session once.
        for row in rows where row.kind == .clock {
            guard let id = UUID(uuidString: row.id), known.contains(id) else { continue }
            if s.stoppedClocks.contains(where: { $0.jobID == id }) { continue }
            let i = s.activeClocks.firstIndex { $0.jobID == id }
            if let i, s.activeClocks[i].needsPush { continue }
            if row.isDeleted {
                if let i { s.activeClocks.remove(at: i); changed += 1 }
            } else if let incoming = CloudSync.clock(from: row) {
                if let i {
                    if !incoming.contentEquals(s.activeClocks[i]) { changed += 1 }
                    s.activeClocks[i] = incoming
                } else {
                    s.activeClocks.append(incoming); changed += 1
                }
            }
        }

        // --- What the server turns out not to have ---------------------------
        if complete {
            let there = Set(rows.map(\.key))
            func missing(_ r: CloudSync.Row) -> Bool { !there.contains(r.key) }
            if missing(CloudSync.row(from: s.settings)) { s.settings.needsPush = true }
            for i in s.jobs.indices where missing(CloudSync.row(from: s.jobs[i])) { s.jobs[i].needsPush = true }
            for i in s.days.indices where missing(CloudSync.row(from: s.days[i])) { s.days[i].needsPush = true }
            for i in s.periods.indices where missing(CloudSync.row(from: s.periods[i])) { s.periods[i].needsPush = true }
            for i in s.activeClocks.indices where missing(CloudSync.row(from: s.activeClocks[i])) {
                s.activeClocks[i].needsPush = true
            }
        }

        // Writing an identical store back would redraw every view for nothing,
        // every few seconds, all day.
        if changed > 0 || complete {
            mutate { $0 = s }
            startTickingIfNeeded(); stopTickingIfIdle()
        }
        return changed
    }
}
