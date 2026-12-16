import CloudKit
import XCTest
@testable import FunStreak

/// The invite error alert shows the real cause: step, CloudKit code, partial errors. And a full iCloud, even inside a
/// partial failure, is never "Something went wrong".
final class CloudErrorReportTests: XCTestCase {
    private let hubZone = CKRecordZone.ID(zoneName: "ss-hub-1234abcd-0000-0000-0000-000000000000", ownerName: CKCurrentUserDefaultName)

    private func partial(_ inner: [AnyHashable: Error]) -> CKError {
        CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: inner])
    }

    func testAFullICloudIsNamedEvenInsideAPartialFailure() {
        let goal = CKRecord.ID(recordName: "goal", zoneID: hubZone)
        let roster = CKRecord.ID(recordName: "roster-_abc123", zoneID: hubZone)
        let e = partial([goal: CKError(.quotaExceeded), roster: CKError(.batchRequestFailed)])
        XCTAssertEqual(CKErrorMapper.map(e), .quota)
        XCTAssertEqual(CKErrorMapper.map(CKError(.quotaExceeded)), .quota)
        XCTAssertEqual(AppModel.message(for: e), SharingTexts.iCloudFull)
        XCTAssertEqual(AppModel.message(for: StepFailure(step: .saveHubRecords, error: BackendError.quota)), SharingTexts.iCloudFull)
        XCTAssertEqual(AppModel.message(for: BackendError.quota), SharingTexts.iCloudFull, "sync, join and leave use the same words")
        XCTAssertTrue(SharingTexts.iCloudFull.contains("iCloud"))
    }

    /// Build 65 on a phone: "Cannot create new type cloudkit.share in production schema" (CKError 12).
    func testAMissingProductionTypeSaysUpdateTheApp() {
        let text = "Error saving record cloudkit.zoneshare: Cannot create new type cloudkit.share in production schema"
        let gap = CKError(.invalidArguments, userInfo: [NSLocalizedDescriptionKey: text])
        XCTAssertEqual(CKErrorMapper.map(gap), .schemaNotReady)
        let field = CKError(.serverRejectedRequest, userInfo: [NSDebugDescriptionErrorKey: "Cannot create or modify field 'x' in record 'FSRecord' in production schema"])
        XCTAssertEqual(CKErrorMapper.map(field), .schemaNotReady)
        let share = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: hubZone)
        XCTAssertEqual(CKErrorMapper.map(partial([share: gap])), .schemaNotReady, "also inside a partial failure")
        XCTAssertEqual(AppModel.message(for: StepFailure(step: .createShare, error: CKErrorMapper.map(gap))),
                       SharingTexts.schemaNotReady)
        XCTAssertEqual(CKErrorMapper.map(CKError(.invalidArguments)), .other("CKError 12"), "a plain 12 stays as it was")
    }

    func testAPartialFailureUsesItsRealInnerError() {
        let goal = CKRecord.ID(recordName: "goal", zoneID: hubZone)
        let other = CKRecord.ID(recordName: "x", zoneID: hubZone)
        let e = partial([goal: CKError(.permissionFailure), other: CKError(.batchRequestFailed)])
        XCTAssertEqual(CKErrorMapper.map(e), .permissionDenied(ZoneRef(name: "", owner: "")))
    }

    func testTheReportNamesStepCodePartsAndNoPrivateText() {
        let goal = CKRecord.ID(recordName: "goal", zoneID: hubZone)
        let roster = CKRecord.ID(recordName: "roster-_abc123", zoneID: hubZone)
        let e = partial([goal: CKError(.serverRejectedRequest), roster: CKError(.batchRequestFailed)])
        let f = StepFailure(step: .saveHubRecords, error: CKErrorMapper.map(e), raw: e)
        let text = CloudErrorReport.text(f, build: "0.1.0 (65)")
        XCTAssertTrue(text.contains("build: 0.1.0 (65)"))
        XCTAssertTrue(text.contains("step: save hub records"))
        XCTAssertTrue(text.contains("error: CKErrorDomain 2 partialFailure"), text)
        XCTAssertTrue(text.contains("partial: record goal in ss-hub: 15 serverRejectedRequest"), text)
        XCTAssertTrue(text.contains("partial: record roster in ss-hub: 22 batchRequestFailed"), text)
        XCTAssertTrue(text.contains("description: "))
        XCTAssertFalse(text.contains("1234abcd"), "no zone ids")
        XCTAssertFalse(text.contains("_abc123"), "no iCloud user ids")
        XCTAssertEqual(CloudErrorReport.oneLine(f), "step: save hub records · CKError 2 partialFailure · inside: 15 serverRejectedRequest")
    }

    /// The real description from the simulator run (19:25): the zone id must not reach the clipboard.
    func testTheDescriptionHasNoZoneOrUserIDs() {
        let raw = "Error saving record <CKRecordID: 0x1039cc680; recordName=cloudkit.zoneshare, zoneID=ss-hub-a9074521-5f80-42fe-8920-9ff9bc961ee1:__defaultOwner__> to server: Quota exceeded"
        let clean = CloudErrorReport.scrub(raw)
        XCTAssertEqual(clean, "Error saving record <CKRecordID: 0x…; recordName=cloudkit.zoneshare, zoneID=ss-hub> to server: Quota exceeded")
        XCTAssertEqual(CloudErrorReport.scrub("in ss-m-abc-_0123456789abcdef0123456789abcdef and ss-inbox-x-y"), "in ss-m and ss-inbox")
        XCTAssertEqual(CloudErrorReport.scrub("by _0123456789abcdef0123456789abcdef"), "by <user>")
        let e = CKError(.quotaExceeded, userInfo: [NSLocalizedDescriptionKey: raw])
        let text = CloudErrorReport.text(StepFailure(step: .createShare, error: e), build: "x")
        XCTAssertFalse(text.contains("a9074521"), text)
        XCTAssertTrue(text.contains("zoneID=ss-hub>"), text)
    }

    func testServerRecordAndRetryAreReported() {
        let server = CKRecord(recordType: CloudKitBackend.recordType, recordID: CKRecord.ID(recordName: "goal", zoneID: hubZone))
        let e = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server, CKErrorRetryAfterKey: 3.0])
        let text = CloudErrorReport.text(StepFailure(step: .createShare, error: e), build: "x")
        XCTAssertTrue(text.contains("14 serverRecordChanged"), text)
        XCTAssertTrue(text.contains("server record: FSRecord goal, tag none"), text)
        XCTAssertTrue(text.contains("retry after: 3 s"), text)
    }

    func testANonCloudKitErrorStillSaysWhere() {
        let f = StepFailure(step: .presentSheet, error: BackendError.other("no screen"))
        XCTAssertEqual(CloudErrorReport.oneLine(f), "step: present sheet · error: other(\"no screen\")")
        XCTAssertEqual(CloudErrorReport.codeText(15), "15 serverRejectedRequest")
        XCTAssertEqual(CloudErrorReport.codeText(99), "99 unknown")
        XCTAssertEqual(CloudErrorReport.zoneKind("ss-m-abc-def"), "ss-m")
        XCTAssertEqual(CloudErrorReport.zoneKind("ss-inbox-abc"), "ss-inbox")
    }

    func testAStepWrapperNamesTheStepAndKeepsTheRawError() async {
        do {
            _ = try await cloudStep(.createZone) { () async throws -> Int in throw CKErrorMapper.map(CKError(.badContainer)) }
            XCTFail("should throw")
        } catch let f as StepFailure {
            XCTAssertEqual(f.step, .createZone)
            XCTAssertEqual((f.raw as? CKError)?.code, .badContainer, "the raw code survives the mapping")
        } catch { XCTFail("not a StepFailure: \(error)") }
    }
}
