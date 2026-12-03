import XCTest
@testable import FunStreak

/// M4b: the sharing review's test gaps (docs/SHARING_CODE_REVIEW_M3a_M4.md), on two or three fake phones.
extension SharedStreakSyncTests {
    private func inviteAndJoin(_ owner: SPhone, _ p: SPhone, _ id: UUID, habit: Habit, lookup: String) async throws {
        cloud.directory[lookup] = p.phone.user
        try await owner.shared.invite(id, lookup: lookup)
        try await p.shared.join(try await p.shared.accept(URL(string: owner.streak(id)!.cloud!.hubShareURL!)!), habit: habit.id)
        await converge([owner, p], rounds: 6)
    }

    private func passTime(_ phones: [SPhone]) async {
        await converge(phones, rounds: 2)
        clock.date += 2 * 3600
        await converge(phones, rounds: 4)
    }

    // #1 Rejoin after a leave is a new stay; the earlier stay's days stay theirs.
    func testRejoinAfterLeavingIsANewMembership() async throws {
        let (a, b, id, readA, readB) = try await pair()
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        try await b.shared.leave(id)
        await passTime([a])
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "B" }?.state, .left)
        clock.advance(days: 1)
        try await inviteAndJoin(a, b, id, habit: readB, lookup: "b2@example.com")
        let entry = a.streak(id)?.cloud?.roster.first { $0.userID == "B" }
        XCTAssertEqual(entry?.state, .approved, "back in")
        XCTAssertEqual(entry?.stint, 1)
        XCTAssertEqual(entry?.previous?.count, 1)
        let rows = a.streak(id)!.members.filter { $0.userID == "B" }
        XCTAssertEqual(rows.count, 2, "the old stay is kept as a left row")
        XCTAssertEqual(Set(rows.map(\.memberID)).count, rows.count)
        XCTAssertEqual(rows.filter { $0.leftDay != nil }.count, 1)
        XCTAssertEqual(b.streak(id)?.cloud?.joinState, .joined)
    }

    // #1 Rejoin after a removal.
    func testRejoinAfterRemoval() async throws {
        let (a, b, id, _, readB) = try await pair()
        try await a.shared.remove(id, user: "B")
        await passTime([a, b])
        XCTAssertNotNil(b.streak(id)?.endedDay, "B finished with a read-only copy")
        clock.advance(days: 1)
        try await inviteAndJoin(a, b, id, habit: readB, lookup: "b3@example.com")
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "B" }?.state, .approved)
        XCTAssertEqual(b.streak(id)?.cloud?.joinState, .joined)
        XCTAssertNil(b.streak(id)?.endedDay)
    }

    // #2 A removed member who is the oldest does not take the streak over.
    func testARemovedOldestMemberDoesNotTakeOver() async throws {
        let (a, b, id, _, _) = try await pair()
        let c = SPhone("C", cloud: cloud, clock: clock)
        clock.advance(days: 1)
        try await inviteAndJoin(a, c, id, habit: c.habit("Read"), lookup: "c@example.com")
        await converge([a, b, c])
        try await a.shared.remove(id, user: "B")                       // B is older than C
        await passTime([a, b, c])
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "B" && SharedZones.isHub($0.name) }, "no forked hub")
        XCTAssertNotNil(b.streak(id)?.endedDay)
        XCTAssertNil(b.streak(id)?.cloud)
        XCTAssertEqual(c.streak(id)?.cloud?.ownerUserID, "A", "C still follows the real owner")
    }

    // #7 Offline leave changes nothing; online it goes through.
    func testAnOfflineLeaveKeepsTheStreakUntilItWorks() async throws {
        let (_, b, id, _, _) = try await pair()
        b.phone.backend.isOffline = true
        do { try await b.shared.leave(id); XCTFail("left while offline") } catch {}
        XCTAssertNotNil(b.streak(id), "kept, so the leave can be tried again")
        b.phone.backend.isOffline = false
        try await b.shared.leave(id)
        XCTAssertNil(b.streak(id))
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "B" }, "B's zone is gone")
    }

    // #3 Caps are per person: one person's flood does not push out another's days.
    func testCapsArePerPerson() async throws {
        let (a, b, id, _, readB) = try await pair()
        let zone = b.streak(id)!.cloud!.myZone
        clock.advance(days: 1)
        b.checkIn(readB)
        await converge([a, b])
        // B floods their zone with results for a habit that is not the linked one: ignored, and the real day stays.
        let junk = (0..<500).map { i in
            RecordDraft(zone: zone, name: "junk-\(i)", kind: Kind.result,
                        payload: SharedCodec.encode(ResultPayload(habitID: UUID(), day: b.today, status: .done, updatedAt: Date(),
                                                                  timeZoneID: "UTC", settled: false, saved: nil)))
        }
        try await b.phone.backend.save(junk)
        await converge([a, b])
        let bID = a.streak(id)!.members.first { $0.userID == "B" }!.memberID
        XCTAssertTrue(a.phone.data.results.contains { $0.memberID == bID && $0.day == b.today && $0.isSuccess })
        XCTAssertLessThanOrEqual(a.phone.data.results.filter { $0.memberID == bID }.count, SharedStreakSharing.resultsPerMember)
    }

    // #4 After a hand-off the creator's first day is still the start day on every phone.
    func testTheCreatorStaysTheCreatorAfterAHandOff() async throws {
        let (a, b, c, id, _) = try await trioForM4b()
        XCTAssertEqual(c.streak(id)?.creatorUserID, "A")
        try await a.shared.leave(id)
        await passTime([b, c])
        await converge([b, c], rounds: 6)
        XCTAssertEqual(b.streak(id)?.cloud?.isOwner, true)
        XCTAssertEqual(c.streak(id)?.creatorUserID, "A", "kept through the hand-off")
        let aRow = c.streak(id)?.members.first { $0.userID == "A" }
        XCTAssertEqual(aRow?.isCreator, true)
    }

    // #5 Privacy: no contact name, email or phone in any shared record.
    func testNoContactDetailsInSharedRecords() async throws {
        let (a, _, id, _, _) = try await pair()
        cloud.directory["pal@example.com"] = "P"
        try await a.shared.invite(id, lookup: "pal@example.com")
        let p = SPhone("P", cloud: cloud, clock: clock)
        _ = try await p.shared.accept(URL(string: a.streak(id)!.cloud!.hubShareURL!)!)    // accepted, not joined yet
        await converge([a], rounds: 2)
        for (_, zone) in cloud.zones {
            for rec in zone.records.values {
                let text = String(decoding: rec.payload, as: UTF8.self)
                XCTAssertFalse(text.contains("@example.com"), "\(rec.kind) carries an email")
            }
        }
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "P" }?.name, "", "a pending entry has no name")
        XCTAssertEqual(a.streak(id)?.cloud?.invitedNames, ["pal@example.com"], "the lookup text stays on the owner's phone")
    }

    // #6 Cancel on the join sheet gives the invitation back; an unanswered one is offered again.
    func testCancellingTheJoinSheetGivesTheInvitationBack() async throws {
        let (a, _, id, _, _) = try await pair()
        cloud.directory["c@example.com"] = "C"
        try await a.shared.invite(id, lookup: "c@example.com")
        let c = SPhone("C", cloud: cloud, clock: clock)
        let pending = try await c.shared.accept(URL(string: a.streak(id)!.cloud!.hubShareURL!)!)
        let offered = await c.shared.unansweredInvites()
        XCTAssertEqual(offered.map(\.streakID), [id], "offered again if the app closed")
        await c.shared.cancel(pending)
        let hub = a.streak(id)!.cloud!.hubZone
        XCTAssertFalse(cloud.zones[hub]?.share?.participants["C"]?.accepted ?? false)
        let offeredAfter = await c.shared.unansweredInvites()
        XCTAssertTrue(offeredAfter.isEmpty)
    }

    // #10 End while a member is offline: they get the end and the final periods later.
    func testEndWhileAMemberIsOffline() async throws {
        let (a, b, id, readA, readB) = try await pair()
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        clock.advance(days: 2)
        a.phone.update { d in
            let i = d.sharedStreaks.firstIndex { $0.id == id }!
            d.sharedStreaks[i].ledger = SharedStreakRules().extendLedger(d.sharedStreaks[i], results: ResultIndex.index(d.results),
                                                                          now: self.clock.date, today: a.today)
        }
        b.phone.backend.isOffline = true
        try await a.shared.end(id)
        b.phone.backend.isOffline = false
        await converge([b], rounds: 2)
        XCTAssertNotNil(b.streak(id)?.endedDay)
        XCTAssertEqual(b.streak(id)?.ownerLedger, a.streak(id)?.ledger, "the final periods arrived before B left")
        XCTAssertNil(b.streak(id)?.cloud)
        await converge([a], rounds: 2)
        XCTAssertNil(a.streak(id)?.cloud, "the owner leaves too once everyone has gone")
        XCTAssertNil(cloud.zones.keys.first { SharedZones.isHub($0.name) })
    }

    // Owner leaves with one member: the member keeps a solo copy that waits; the last member leaving clears iCloud.
    func testOwnerLeavesWithOneMemberThenTheLastOneLeaves() async throws {
        let (a, b, id, _, _) = try await pair()
        try await a.shared.leave(id)
        await passTime([b])
        XCTAssertEqual(b.streak(id)?.cloud?.isOwner, true, "B carries on alone")
        if case .waiting = b.status(id).state {} else { XCTFail("B alone waits for others") }
        try await b.shared.leave(id)
        XCTAssertTrue(cloud.zones.keys.filter { $0.name.contains(id.uuidString.lowercased()) }.isEmpty, "nothing left in iCloud")
    }

    // #8 An older build never rewrites a goal from a newer one.
    func testAnUnsupportedStreakIsNotRewritten() async throws {
        let (a, b, id, _, _) = try await pair()
        a.phone.update { d in
            let i = d.sharedStreaks.firstIndex { $0.id == id }!
            d.sharedStreaks[i].unsupported = true
        }
        do { try await a.shared.end(id); XCTFail() } catch {}
        do { try await a.shared.remove(id, user: "B"); XCTFail() } catch {}
        await converge([a, b])
        XCTAssertNil(b.streak(id)?.endedDay)
    }

    // Two syncs at once on one phone end in one consistent state.
    func testTwoReconcilesAtOnceAgree() async throws {
        let (a, b, id, _, _) = try await pair()
        async let one = a.shared.reconcileAll()
        async let two = a.shared.reconcileAll()
        _ = try await (one, two)
        XCTAssertEqual(a.streak(id)?.members.count, 2)
        XCTAssertEqual(a.streak(id)?.cloud?.roster.filter { $0.state == .approved }.count, 2)
        XCTAssertEqual(b.streak(id)?.cloud?.joinState, .joined)
    }

    // #21 A failed share leaves no half-written cloud state.
    func testAFailedShareLeavesNothingHalfDone() async throws {
        let a = SPhone("A", cloud: cloud, clock: clock)
        let h = a.habit("Read")
        let id = UUID()
        a.phone.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                                    startDay: a.today, firstWeekday: 2),
                                                   members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: h.id,
                                                                                joinDay: a.today, isCreator: true, timeZoneID: Phone.tz.identifier)],
                                                   createdDay: a.today)]
        cloud.failNextWrite = .quota
        do { try await a.shared.share(id); XCTFail() } catch {}
        XCTAssertNil(a.streak(id)?.cloud, "not marked as shared")
        try await a.shared.share(id)
        XCTAssertNotNil(a.streak(id)?.cloud)
    }

    private func trioForM4b() async throws -> (SPhone, SPhone, SPhone, UUID, [Habit]) {
        let (a, b, id, readA, readB) = try await pair()
        let c = SPhone("C", cloud: cloud, clock: clock)
        let readC = c.habit("Read")
        clock.advance(days: 1)
        try await inviteAndJoin(a, c, id, habit: readC, lookup: "c@example.com")
        await converge([a, b, c])
        return (a, b, c, id, [readA, readB, readC])
    }
}
