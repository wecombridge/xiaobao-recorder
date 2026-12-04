import Foundation
import XCTest
@testable import KeeperCore

private actor WorkflowMock: RecorderCloudTransport {
    var requests: [RecorderCloudRequest] = []
    var hash = ""
    var bytes = ""
    var transcript: String
    var failSubmit = false
    var failQwen = false
    var pending = false
    var terminal: String?
    var failQwenAt: Int?
    var qwenCalls = 0
    var cancelOnSubmit = false
    var failUploadAfterStore = false
    var qwenOutput: String
    func interruptFirstUpload() { failUploadAfterStore = true }
    func cancelAfterSubmission() { cancelOnSubmit = true }
    init(transcript: String = "合成会议记录。", failSubmit: Bool = false, failQwen: Bool = false, pending: Bool = false, terminal: String? = nil, failQwenAt: Int? = nil, qwenOutput: String = "# 合成产物\n要点与待办。") { self.transcript = transcript; self.failSubmit = failSubmit; self.failQwen = failQwen; self.pending = pending; self.terminal = terminal; self.failQwenAt = failQwenAt; self.qwenOutput = qwenOutput }
    func send(_ r: RecorderCloudRequest) async throws -> RecorderCloudResponse {
        requests.append(r)
        func json(_ value: [String: Any]) throws -> RecorderCloudResponse { .init(status: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: value)) }
        if r.method == "HEAD" { return .init(status: hash.isEmpty ? 404 : 200, headers: ["Content-Length": bytes, "x-oss-meta-sha256": hash], body: Data()) }
        if r.method == "PUT" {
            hash = r.headers["x-oss-meta-sha256"]!; bytes = r.headers["Content-Length"]!
            if failUploadAfterStore { failUploadAfterStore = false; throw NSError(domain: "SECRET transport after stored upload", code: 1) }
            return .init(status: 200, headers: [:], body: Data())
        }
        if r.url.path == "/api/v1/services/audio/asr/transcription" {
            if failSubmit { throw NSError(domain: "SECRET signedURL", code: 1) }
            if cancelOnSubmit { withUnsafeCurrentTask { $0?.cancel() } }
            return try json(["output": ["task_id": "task-synthetic"]])
        }
        if r.url.path.hasPrefix("/api/v1/tasks/") {
            if let terminal { return try json(["output": ["task_status": terminal]]) }
            if pending { return try json(["output": ["task_status": "RUNNING"]]) }
            return try json(["output": ["task_status": "SUCCEEDED", "results": [["subtask_status": "SUCCEEDED", "transcription_url": "https://synthetic.aliyuncs.com/result"]]]])
        }
        if r.url.host == "synthetic.aliyuncs.com" { return try json(["transcripts": [["sentences": [["begin_time": 0, "end_time": 20, "text": transcript]]]]]) }
        qwenCalls += 1
        if failQwen || failQwenAt == qwenCalls { throw NSError(domain: "SECRET signedURL", code: 1) }
        return try json(["choices": [["finish_reason": "stop", "message": ["content": qwenOutput]]]])
    }
    func captured() -> [RecorderCloudRequest] { requests }
}

private actor WorkflowGate {
    var entered = false
    var waiter: CheckedContinuation<Void, Never>?
    var releaseWaiter: CheckedContinuation<Void, Never>?
    func pause() async {
        entered = true; waiter?.resume(); waiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitForEntry() async { if !entered { await withCheckedContinuation { waiter = $0 } } }
    func release() { releaseWaiter?.resume(); releaseWaiter = nil }
}
private actor GatedWorkflowTransport: RecorderCloudTransport {
    let mock = WorkflowMock()
    let gate: WorkflowGate
    var first = true
    init(gate: WorkflowGate) { self.gate = gate }
    func send(_ request: RecorderCloudRequest) async throws -> RecorderCloudResponse {
        if first { first = false; await gate.pause() }
        return try await mock.send(request)
    }
}

final class RecorderCloudWorkflowTests: XCTestCase {
    private func fixture() throws -> SessionRecord {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("RecorderWorkflow-" + UUID().uuidString)
        try RecordingFolders.prepareRoot(root: root)
        let a = try ContinuousArchive(parent: root, segmentSeconds: 1, layout: .fixedSession, reserveBytes: 0)
        try a.appendCompressed(Array(repeating: 0, count: 80)); try a.appendPCM(Data(repeating: 0, count: 1280)); try a.finish(complete: true, reason: "finished")
        return try SessionLibrary.session(at: a.directory)
    }
    private func configuration(prefix: String = "recordings") throws -> CloudConfigurationFields { try .init(apiKey: "SYNTHETIC_KEY", accessKeyID: "SYNTHETIC_ID", accessKeySecret: "SYNTHETIC_SECRET", endpoint: "https://oss-cn-beijing.aliyuncs.com", bucket: "synthetic-bucket", prefix: prefix) }
    private func workflow(_ mock: WorkflowMock) -> RecorderCloudWorkflow { .init(transport: mock, pollDelay: {}) }
    func testCompleteWorkflowPublishesFourProductsAndRetainsSources() async throws {
        let session = try fixture(), mock = WorkflowMock(); let w = workflow(mock)
        let result = try await w.process(session: session, configuration: configuration())
        XCTAssertEqual(result.audioURL.lastPathComponent, "audio.wav")
        for name in ["transcript.txt", "transcript.json", "summary.md", "minutes.md", "pcm-00000000.wav", "compressed-00000000.siren"] { XCTAssertTrue(FileManager.default.fileExists(atPath: session.directory.appendingPathComponent(name).path)) }
        let store = try SessionArtifactStore(sessionDirectory: session.directory)
        XCTAssertEqual(try store.readTask(runID: result.runID)?["phase"], "complete")
        let before = await mock.captured().count
        _ = try await w.process(session: session, configuration: configuration())
        let after = await mock.captured().count; XCTAssertEqual(before, after)
    }
    func testSubmissionUncertainNeverAutomaticallyResubmitsAndChangedConfigurationRejected() async throws {
        let session = try fixture(), mock = WorkflowMock(failSubmit: true)
        do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat); XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
        let next = WorkflowMock()
        do { _ = try await workflow(next).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let requests = await next.captured(); XCTAssertTrue(requests.isEmpty)
        do { _ = try await workflow(next).process(session: session, configuration: configuration(prefix: "changed")); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .changedInput) }
        let result = try await workflow(next).process(session: session, configuration: configuration(), allowRepeatPaidRequest: true)
        XCTAssertFalse(result.runID.isEmpty)
    }
    func testQwenUncertainDoesNotRepeatASROrQwenWithoutConsent() async throws {
        let session = try fixture(), mock = WorkflowMock(failQwen: true)
        do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let next = WorkflowMock()
        do { _ = try await workflow(next).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let requests = await next.captured(); XCTAssertTrue(requests.isEmpty)
        _ = try await workflow(next).process(session: session, configuration: configuration(), allowRepeatPaidRequest: true)
        let resumed = await next.captured(); XCTAssertEqual(resumed.filter { $0.method == "POST" }.count, 2); XCTAssertFalse(resumed.contains { $0.url.path.contains("/audio/asr/") })
    }
    func testTaskIDResumeOnlyPollsAndTimesOutWithoutCancellationRequest() async throws {
        let session = try fixture(), mock = WorkflowMock(pending: true)
        do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .stillProcessing) }
        let next = WorkflowMock(); _ = try await workflow(next).process(session: session, configuration: configuration())
        let requests = await next.captured(); XCTAssertEqual(requests.first?.method, "GET"); XCTAssertFalse(requests.contains { $0.url.path.contains("/audio/asr/") || $0.method == "DELETE" })
    }
    func testLongTranscriptTailCoveredAndIntermediateCacheReused() async throws {
        let session = try fixture(), text = String(repeating: "合成🙂", count: 5000) + "UNIQUE_FINAL_TAIL", mock = WorkflowMock(transcript: text)
        _ = try await workflow(mock).process(session: session, configuration: configuration())
        let requests = await mock.captured()
        let qwenBodies = requests.filter { $0.url.path.contains("chat/completions") }.compactMap(\.body).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(qwenBodies.filter { $0.contains("UNIQUE_FINAL_TAIL") }.count, 2)
        let store = try SessionArtifactStore(sessionDirectory: session.directory), run = try XCTUnwrap(store.latestRunID())
        XCTAssertNotNil(try store.readArtifact(runID: run, name: "summary-level0-chunk0.md"))
    }
    func testCrashAfterChunkWriteReusesArtifactWithoutPaidRepeat() async throws {
        let session = try fixture(), transcript = String(repeating: "A", count: 6000) + String(repeating: "B", count: 6000) + "LAST"
        do { _ = try await workflow(WorkflowMock(transcript: transcript, failQwenAt: 2)).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let store = try SessionArtifactStore(sessionDirectory: session.directory), run = try XCTUnwrap(store.latestRunID())
        XCTAssertNotNil(try store.readArtifact(runID: run, name: "summary-level0-chunk0.md"))
        // Simulates power loss after durable artifact receipt but before qwenInFlight=false WAL.
        try store.writeArtifact(runID: run, name: "summary-level0-chunk1.md", data: Data("已持久化块1".utf8))
        let mock = WorkflowMock(); _ = try await workflow(mock).process(session: session, configuration: configuration())
        let bodies = await mock.captured().compactMap(\.body).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(bodies.filter { $0.contains(String(repeating: "A", count: 6000)) }.count, 1) // minutes only; summary reused
        XCTAssertEqual(bodies.filter { $0.contains(String(repeating: "B", count: 6000)) }.count, 1) // minutes only
    }
    func testInterruptedUploadResumesWithHashAndLengthHEADWithoutSecondPUT() async throws {
        let session = try fixture(), mock = WorkflowMock(); await mock.interruptFirstUpload()
        let w = workflow(mock)
        do { _ = try await w.process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .cloud); XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
        _ = try await w.process(session: session, configuration: configuration())
        let requests = await mock.captured()
        XCTAssertEqual(requests.filter { $0.method == "PUT" }.count, 1)
        XCTAssertEqual(requests.filter { $0.method == "HEAD" }.count, 2)
    }
    func testRepeatConsentIsNotRetainedByActorAfterAnotherUncertainRequest() async throws {
        let session = try fixture(), first = WorkflowMock(failSubmit: true)
        do { _ = try await workflow(first).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let second = WorkflowMock(failQwen: true), w = workflow(second)
        do { _ = try await w.process(session: session, configuration: configuration(), allowRepeatPaidRequest: true); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let before = await second.captured().count
        do { _ = try await w.process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .requiresPaidRepeat) }
        let after = await second.captured().count; XCTAssertEqual(before, after)
    }
    func testTerminalFailureNeverResubmitsEvenWithRepeatConsent() async throws {
        for terminal in ["FAILED", "CANCELED"] {
            let session = try fixture(), mock = WorkflowMock(terminal: terminal)
            do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .remoteFailed) }
            let next = WorkflowMock()
            do { _ = try await workflow(next).process(session: session, configuration: configuration(), allowRepeatPaidRequest: true); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .remoteFailed) }
            let requests = await next.captured(); XCTAssertTrue(requests.isEmpty)
        }
    }
    func testChangedMergedInputAndIncompleteQwenAreNotComplete() async throws {
        let session = try fixture(), mock = WorkflowMock(qwenOutput: String(repeating: "长", count: 3001))
        do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .incompleteOutput) }
        let store = try SessionArtifactStore(sessionDirectory: session.directory), run = try XCTUnwrap(store.latestRunID())
        XCTAssertEqual(try store.readTask(runID: run)?["phase"], "qwenUncertain")
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.directory.appendingPathComponent("summary.md").path))
        let file = try FileHandle(forWritingTo: session.directory.appendingPathComponent("pcm-00000000.wav"))
        try file.seek(toOffset: 44); try file.write(contentsOf: Data([1, 2])); try file.close()
        do { _ = try await workflow(WorkflowMock()).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .changedInput) }
        for error in [RecorderCloudWorkflowError.requiresPaidRepeat, .remoteFailed, .stillProcessing, .busy, .changedInput, .cancelled, .invalidSession, .incompleteOutput, .storage, .cloud] { XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
    }
    func testTwoActorsAndSameActorCannotEnterAcrossNetworkAwait() async throws {
        let session = try fixture(), configuration = try configuration(), gate = WorkflowGate(), transport = GatedWorkflowTransport(gate: gate)
        let first = RecorderCloudWorkflow(transport: transport, pollDelay: {}), second = RecorderCloudWorkflow(transport: transport, pollDelay: {})
        let running = Task { try await first.process(session: session, configuration: configuration) }
        await gate.waitForEntry()
        do { _ = try await first.process(session: session, configuration: configuration); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .busy) }
        do { _ = try await second.process(session: session, configuration: configuration); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .busy) }
        await gate.release(); _ = try await running.value
    }
    func testCancellationAfterSuccessfulSubmitStillPersistsTaskID() async throws {
        let session = try fixture(), config = try configuration(), mock = WorkflowMock()
        await mock.cancelAfterSubmission()
        let w = workflow(mock)
        let running = Task { try await w.process(session: session, configuration: config) }
        do { _ = try await running.value; XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .cancelled) }
        let store = try SessionArtifactStore(sessionDirectory: session.directory), run = try XCTUnwrap(store.latestRunID())
        XCTAssertEqual(try store.readTask(runID: run)?["taskID"], "task-synthetic")
    }
    func testCancellationDuringPollingPreservesRemoteTaskAndDoesNotDelete() async throws {
        let session = try fixture(), configuration = try configuration(), gate = WorkflowGate(), mock = WorkflowMock(pending: true)
        let w = RecorderCloudWorkflow(transport: mock, pollDelay: { await gate.pause() })
        let running = Task { try await w.process(session: session, configuration: configuration) }
        await gate.waitForEntry(); running.cancel(); await gate.release()
        do { _ = try await running.value; XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .cancelled) }
        let store = try SessionArtifactStore(sessionDirectory: session.directory), run = try XCTUnwrap(store.latestRunID())
        XCTAssertEqual(try store.readTask(runID: run)?["taskID"], "task-synthetic")
        let requests = await mock.captured(); XCTAssertFalse(requests.contains { $0.method == "DELETE" })
    }
    func testExternalProcessingLockAndCancelledTaskStopBeforeCloud() async throws {
        let session = try fixture(), mock = WorkflowMock(), store = try SessionArtifactStore(sessionDirectory: session.directory)
        let lock = try store.acquireProcessingLock()
        do { _ = try await workflow(mock).process(session: session, configuration: configuration()); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .busy) }
        try lock.verify()
        let requests = await mock.captured(); XCTAssertTrue(requests.isEmpty)
        let other = try fixture(), config = try configuration(), w = workflow(mock)
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await w.process(session: other, configuration: config) }
        do { _ = try await task.value; XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudWorkflowError, .cancelled) }
    }
}
