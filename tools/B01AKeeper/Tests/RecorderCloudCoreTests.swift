import XCTest
import KeeperCore

private actor CloudMock: RecorderCloudTransport {
    var replies: [RecorderCloudResponse]
    var requests: [RecorderCloudRequest] = []
    init(_ json: [String], status: Int = 200) { replies = json.map { .init(status: status, headers: [:], body: Data($0.utf8)) } }
    func send(_ request: RecorderCloudRequest) async throws -> RecorderCloudResponse {
        requests.append(request)
        guard !replies.isEmpty else { throw NSError(domain: "SECRET URL", code: 1) }
        return replies.removeFirst()
    }
    func captured() -> [RecorderCloudRequest] { requests }
}

private struct CloudResponseMock: RecorderCloudTransport {
    let response: RecorderCloudResponse
    init(_ response: RecorderCloudResponse) { self.response = response }
    func send(_ request: RecorderCloudRequest) async throws -> RecorderCloudResponse { response }
}

final class RecorderCloudCoreTests: XCTestCase {
    func settings() throws -> RecorderCloudSettings { try .init(ossEndpoint: "https://oss-cn-hangzhou.aliyuncs.com", ossBucket: "test-bucket", objectPrefix: "会议") }
    private func client(_ mock: CloudMock) throws -> RecorderCloudClient { .init(settings: try settings(), credentials: .init(dashscopeKey: "TEST_KEY", ossAccessKeyID: "TEST_ID", ossAccessKeySecret: "TEST_SECRET"), transport: mock) }
    func testWorkspaceAPIBaseValidationAndBackwardCompatibleSettingsCodec() throws {
        let workspace = "https://llm-testworkspace.cn-beijing.maas.aliyuncs.com"
        let settings = try RecorderCloudSettings(ossEndpoint: "https://oss-cn-beijing.aliyuncs.com", ossBucket: "test-bucket", apiBase: workspace + "/")
        XCTAssertEqual(settings.apiBase, workspace)
        let decoded = try JSONDecoder().decode(RecorderCloudSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.apiBase, workspace)
        let legacy = Data("{\"ossEndpoint\":\"https://oss-cn-beijing.aliyuncs.com\",\"ossBucket\":\"test-bucket\",\"objectPrefix\":\"recorder\"}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(RecorderCloudSettings.self, from: legacy).apiBase, "https://dashscope.aliyuncs.com")
        XCTAssertEqual(try RecorderCloudSettings(ossEndpoint: "https://oss-cn-beijing.aliyuncs.com", ossBucket: "test-bucket", apiBase: workspace + ":443/").apiBase, workspace)
        for base in ["http://llm-testworkspace.cn-beijing.maas.aliyuncs.com", workspace + ":444", workspace + "/api", workspace + "?token=secret", workspace + "#fragment", "https://test@llm-testworkspace.cn-beijing.maas.aliyuncs.com", workspace + ".evil.org", "https://llm-testworkspace.cn-shanghai.maas.aliyuncs.com", "https://127.0.0.1", "https://other.aliyuncs.com", workspace + "\n", "https://dashscope.aliyuncs.com/api"] {
            XCTAssertThrowsError(try RecorderCloudSettings(ossEndpoint: "https://oss-cn-beijing.aliyuncs.com", ossBucket: "test-bucket", apiBase: base))
            let encoded = try JSONSerialization.data(withJSONObject: ["ossEndpoint": "https://oss-cn-beijing.aliyuncs.com", "ossBucket": "test-bucket", "objectPrefix": "recorder", "apiBase": base])
            XCTAssertThrowsError(try JSONDecoder().decode(RecorderCloudSettings.self, from: encoded))
        }
    }
    func testSyntheticWorkspaceRequestsUseSelectedOriginAndNeverSendResultBearer() async throws {
        let mock = CloudMock(["{\"output\":{\"task_id\":\"workspace-task\"}}", "{\"output\":{\"task_status\":\"SUCCEEDED\",\"results\":[{\"subtask_status\":\"SUCCEEDED\",\"transcription_url\":\"https://synthetic.aliyuncs.com/result\"}]}}", "{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"summary\"}}]}", "{\"transcripts\":[{\"sentences\":[{\"begin_time\":0,\"end_time\":20,\"text\":\"synthetic\"}]}]}"])
        let settings = try RecorderCloudSettings(ossEndpoint: "https://oss-cn-beijing.aliyuncs.com", ossBucket: "test-bucket", apiBase: "https://llm-testworkspace.cn-beijing.maas.aliyuncs.com/")
        let c = RecorderCloudClient(settings: settings, credentials: .init(dashscopeKey: "SYNTHETIC_KEY", ossAccessKeyID: "SYNTHETIC_ID", ossAccessKeySecret: "SYNTHETIC_SECRET"), transport: mock)
        let signed = try c.signedGETURL(objectKey: "recorder/session/task/audio.wav")
        let id = try await c.submitASR(signedURL: signed, durationSeconds: 1, byteCount: 100)
        guard case .succeeded(let resultURL) = try await c.pollASR(taskID: id) else { return XCTFail() }
        _ = try await c.promptQwen(messages: [.init(role: "user", content: "synthetic")])
        _ = try await c.fetchNormalizedTranscript(resultURL: resultURL, durationSeconds: 1)
        let requests = await mock.captured()
        XCTAssertEqual(requests.prefix(3).map { $0.url.host }, Array(repeating: "llm-testworkspace.cn-beijing.maas.aliyuncs.com", count: 3))
        XCTAssertEqual(requests.prefix(3).map { $0.url.path }, ["/api/v1/services/audio/asr/transcription", "/api/v1/tasks/workspace-task", "/compatible-mode/v1/chat/completions"])
        XCTAssertTrue(requests.prefix(3).allSatisfy { $0.headers["Authorization"] == "Bearer SYNTHETIC_KEY" })
        XCTAssertNil(requests[3].headers["Authorization"])
    }
    func testSettingsRejectMaliciousEndpointsAndPrefixes() throws {
        for endpoint in ["http://oss-cn-hangzhou.aliyuncs.com", "https://oss-cn-hangzhou.aliyuncs.com:443", "https://test@oss-cn-hangzhou.aliyuncs.com", "https://127.0.0.1", "https://oss-us-west-1.aliyuncs.com", "https://oss-cn-hangzhou.aliyuncs.com/a", "https://oss-cn-hangzhou.aliyuncs.com.evil.org"] {
            XCTAssertThrowsError(try RecorderCloudSettings(ossEndpoint: endpoint, ossBucket: "test-bucket"))
        }
        for prefix in ["../bad", "a//b", "a\nb", "/root", "a/%2e%2e"] { XCTAssertThrowsError(try RecorderCloudSettings(ossEndpoint: "https://oss-cn-hangzhou.aliyuncs.com", ossBucket: "test-bucket", objectPrefix: prefix)) }
        XCTAssertThrowsError(try RecorderCloudSettings(ossEndpoint: "https://oss-cn-hangzhou.aliyuncs.com", ossBucket: "Bad"))
    }
    func testSignatureAndExpiryAndDeterministicKey() throws {
        let c = try client(CloudMock([])); let now = Date(timeIntervalSince1970: 1_700_000_000)
        let key = try settings().objectKey(sessionID: "session-1", taskUUID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        XCTAssertEqual(key, "会议/session-1/00000000-0000-0000-0000-000000000001/audio.wav")
        let url = try c.signedGETURL(objectKey: key, now: now)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "Expires" }?.value, "1700007200")
        XCTAssertNotNil(items.first { $0.name == "Signature" }?.value)
        XCTAssertTrue(url.absoluteString.contains("%E4%BC%9A"))
        XCTAssertThrowsError(try c.signedGETURL(objectKey: "../escape", now: now))
        XCTAssertEqual(RecorderOSSSigner.signature(secret: "key", canonical: "The quick brown fox jumps over the lazy dog"), "3nybhbi3iqa8ino29wqQcBydtNk=")
    }
    func testUnicodeChunksCoverTwoHoursIncludingTailAndReduceBudget() throws {
        let text = String(repeating: "会议🙂é。\n", count: 30_000) + "FINAL_TAIL"
        let chunks = try RecorderCloudPlanner.planChunks(text: text, maxCharacters: 6000)
        XCTAssertEqual(chunks.joined(), text); XCTAssertTrue(chunks.allSatisfy { $0.count <= 6000 })
        let groups = try RecorderCloudPlanner.reduceGroups(outputs: chunks, maxCharacters: 6000)
        XCTAssertEqual(groups.flatMap { $0 }.joined(), text)
        XCTAssertThrowsError(try RecorderCloudPlanner.planChunks(text: "", maxCharacters: 10))
        XCTAssertThrowsError(try RecorderCloudPlanner.planChunks(text: text, maxCharacters: 0))
        XCTAssertThrowsError(try RecorderCloudPlanner.reduceGroups(outputs: ["123456"], maxCharacters: 5))
    }
    func testRecoveryNeverResubmitsUnknownOrTerminal() throws {
        var state = RecorderCloudTaskState(objectKey: "prefix/session/task/audio.wav")
        state.phase = .submitting; XCTAssertEqual(state.resumeAction, .requiresExplicitResubmit)
        state.taskID = "task-1"; XCTAssertEqual(state.resumeAction, .pollExistingTask)
        state.phase = .failed; XCTAssertEqual(state.resumeAction, .terminal)
        state.phase = .submissionUncertain; state.taskID = nil; XCTAssertEqual(state.resumeAction, .requiresExplicitResubmit)
        let encoded = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        for forbidden in ["TEST_KEY", "https://", "Bearer", "SECRET"] { XCTAssertFalse(encoded.contains(forbidden)) }
    }
    func testSubmitAndPollAndBearerIsolation() async throws {
        let mock = CloudMock(["{\"output\":{\"task_id\":\"task-1\"}}", "{\"output\":{\"task_status\":\"SUCCEEDED\",\"results\":[{\"subtask_status\":\"SUCCEEDED\",\"transcription_url\":\"https://results.oss-cn-hangzhou.aliyuncs.com/result\"}]}}", "{\"transcripts\":[{\"channel_id\":0,\"sentences\":[{\"begin_time\":0,\"end_time\":1000,\"text\":\"你好！\",\"speaker_id\":\"0\",\"words\":[{\"begin_time\":0,\"end_time\":900,\"text\":\"你好\",\"punctuation\":\"！\"}]}]}]}"])
        let c = try client(mock)
        let url = try c.signedGETURL(objectKey: "会议/s/t/audio.wav", now: Date())
        let id = try await c.submitASR(signedURL: url, durationSeconds: 120, byteCount: 100)
        XCTAssertEqual(id, "task-1")
        guard case .succeeded(let resultURL) = try await c.pollASR(taskID: id) else { return XCTFail() }
        let transcript = try await c.fetchNormalizedTranscript(resultURL: resultURL, durationSeconds: 120)
        XCTAssertEqual(transcript.durationSeconds, 120); XCTAssertEqual(transcript.sentences[0].words[0].punctuation, "！")
        XCTAssertEqual(transcript.text, "你好！")
        let encoded = String(decoding: try JSONEncoder().encode(transcript), as: UTF8.self)
        XCTAssertFalse(encoded.contains("https://")); XCTAssertFalse(encoded.contains("transcription_url"))
        let requests = await mock.captured()
        XCTAssertEqual(requests[0].headers["Authorization"], "Bearer TEST_KEY")
        XCTAssertNil(requests[2].headers["Authorization"])
        XCTAssertTrue(requests.allSatisfy { $0.maxResponseBytes > 0 && $0.maxResponseBytes <= 16 * 1024 * 1024 })
    }
    func testPollStatesAndMalformedResults() async throws {
        for (status, expected) in [("PENDING", RecorderASRPoll.pending), ("RUNNING", .running), ("FAILED", .failed), ("CANCELED", .canceled)] {
            let c = try client(CloudMock(["{\"output\":{\"task_status\":\"\(status)\"}}"])); let value = try await c.pollASR(taskID: "task"); XCTAssertEqual(value, expected)
        }
        for output in ["{\"task_status\":\"BOGUS\"}", "{\"task_status\":\"SUCCEEDED\",\"results\":[]}", "{\"task_status\":\"SUCCEEDED\",\"results\":[{},{}]}", "{\"task_status\":\"SUCCEEDED\",\"results\":[{\"subtask_status\":\"FAILED\",\"transcription_url\":\"https://evil.org\"}]}"] {
            do { _ = try await client(CloudMock(["{\"output\":\(output)}"])).pollASR(taskID: "task"); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
        }
    }
    func testQwenCompletenessAndInputValidation() async throws {
        let mock = CloudMock(["{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"纪要\"}}]}"])
        let result = try await client(mock).promptQwen(messages: [.init(role: "user", content: "原文")], outputBudget: 100)
        XCTAssertEqual(result, "纪要")
        for response in ["{\"choices\":[{\"finish_reason\":\"length\",\"message\":{\"content\":\"partial\"}}]}", "{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\" \"}}]}"] {
            do { _ = try await client(CloudMock([response])).promptQwen(messages: [.init(role: "user", content: "text")]); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
        }
    }
    func testOSSUploadAndResumeVerification() async throws {
        let hash = String(repeating: "a", count: 64)
        let mock = CloudMock([""])
        try await client(mock).upload(file: URL(fileURLWithPath: "/tmp/synthetic-audio.wav"), objectKey: "会议/s/t/audio.wav", byteCount: 100, sha256: hash, now: Date(timeIntervalSince1970: 1_700_000_000))
        let request = await mock.captured()[0]
        XCTAssertEqual(request.method, "PUT"); XCTAssertEqual(request.headers["x-oss-meta-sha256"], hash)
        XCTAssertTrue(request.headers["Authorization"]!.hasPrefix("OSS TEST_ID:")); XCTAssertFalse(request.headers.values.contains { $0.contains("Bearer") })
        XCTAssertNil(request.body); XCTAssertNotNil(request.uploadFile)
        XCTAssertFalse(String(reflecting: request).contains("TEST_ID"))
        XCTAssertFalse(String(reflecting: RecorderCloudResponse(status: 500, headers: [:], body: Data("SECRET".utf8))).contains("SECRET"))
        let head = CloudResponseMock(.init(status: 200, headers: ["Content-Length": "100", "X-Oss-Meta-Sha256": hash], body: Data()))
        let valid = try await RecorderCloudClient(settings: settings(), credentials: .init(dashscopeKey: "x", ossAccessKeyID: "x", ossAccessKeySecret: "x"), transport: head).head(objectKey: "会议/s/t/audio.wav", expectedBytes: 100, sha256: hash)
        XCTAssertTrue(valid)
        let missing = try await client(CloudMock([""], status: 404)).head(objectKey: "会议/s/t/audio.wav", expectedBytes: 100, sha256: hash)
        XCTAssertFalse(missing)
        let mismatch = try await client(CloudMock([""])).head(objectKey: "会议/s/t/audio.wav", expectedBytes: 100, sha256: hash)
        XCTAssertFalse(mismatch)
    }
    func testRedactionAndConfigurationCodableValidation() throws {
        let credentials = RecorderCloudCredentials(dashscopeKey: "SECRET", ossAccessKeyID: "SECRET", ossAccessKeySecret: "SECRET")
        XCTAssertFalse(String(describing: credentials).contains("SECRET")); XCTAssertFalse(String(reflecting: credentials).contains("SECRET"))
        let injected = RecorderCloudClient(settings: try settings(), credentials: .init(dashscopeKey: "bad\r\nheader", ossAccessKeyID: "id", ossAccessKeySecret: "secret"), transport: CloudMock([]))
        XCTAssertThrowsError(try injected.signedGETURL(objectKey: "会议/s/t/audio.wav"))
        let restored = try JSONDecoder().decode(RecorderCloudSettings.self, from: JSONEncoder().encode(settings()))
        XCTAssertEqual(restored.ossBucket, "test-bucket")
        XCTAssertThrowsError(try JSONDecoder().decode(RecorderCloudSettings.self, from: Data("{\"ossEndpoint\":\"http://evil.org\",\"ossBucket\":\"bad\",\"objectPrefix\":\"x\"}".utf8)))
        var state = RecorderCloudTaskState(objectKey: "https://secret.example/key")
        XCTAssertThrowsError(try JSONEncoder().encode(state))
        state.objectKey = "valid/key"; state.taskID = "https://secret.example/task"; XCTAssertThrowsError(try JSONEncoder().encode(state))
        state.taskID = "task\n"; XCTAssertThrowsError(try JSONEncoder().encode(state))
        state.taskID = "task"; state.chunks = [.init(level: 1, index: 0, complete: true)]
        let restoredState = try JSONDecoder().decode(RecorderCloudTaskState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restoredState.chunks[0].level, 1)
        XCTAssertEqual(restoredState.resumeAction, .continueWork)
        XCTAssertThrowsError(try JSONDecoder().decode(RecorderCloudTaskState.self, from: Data("{}".utf8)))
        for error in [RecorderCloudError.invalidSettings, .invalidInput, .limitsExceeded, .transport, .httpStatus, .protocolViolation, .oversizedResponse, .incompleteOutput, .submissionUncertain] { XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
    }
    func testResponseCapsRedirectsMalformedTranscriptAndUncertainSubmit() async throws {
        for response in [RecorderCloudResponse(status: 302, headers: ["Location": "https://evil.org/SECRET"], body: Data("SECRET".utf8)), .init(status: 500, headers: [:], body: Data("SECRET".utf8)), .init(status: 200, headers: [:], body: Data(repeating: 0, count: 2 * 1024 * 1024 + 1)), .init(status: 200, headers: [:], body: Data("not JSON".utf8))] {
            let c = RecorderCloudClient(settings: try settings(), credentials: .init(dashscopeKey: "x", ossAccessKeyID: "x", ossAccessKeySecret: "x"), transport: CloudResponseMock(response))
            do { _ = try await c.pollASR(taskID: "id"); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError); XCTAssertFalse(String(describing: error).contains("SECRET")) }
        }
        let c = try client(CloudMock([])); let signed = try c.signedGETURL(objectKey: "会议/s/t/audio.wav")
        do { _ = try await c.submitASR(signedURL: signed, durationSeconds: 1, byteCount: 100); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudError, .submissionUncertain) }
        for raw in ["{}", "{\"transcripts\":[{}]}", "{\"transcripts\":[{\"sentences\":[{\"begin_time\":-1,\"end_time\":1000,\"text\":\"x\"}]}]}", "{\"transcripts\":[{\"sentences\":[{\"begin_time\":0,\"end_time\":1001,\"text\":\"x\"}]}]}"] {
            do { _ = try await client(CloudMock([raw])).fetchNormalizedTranscript(resultURL: URL(string: "https://results.aliyuncs.com/a")!, durationSeconds: 1); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
        }
    }
    func testTwelveHourDurationBoundariesAndTwoGiBFileLimit() async throws {
        for duration in [7201.0, 43_200.0] {
            let mock = CloudMock(["{\"output\":{\"task_id\":\"task-boundary\"}}", "{\"transcripts\":[{\"sentences\":[{\"begin_time\":0,\"end_time\":\(Int64(duration * 1000)),\"text\":\"synthetic\"}]}]}"])
            let c = try client(mock)
            let signed = try c.signedGETURL(objectKey: "会议/s/t/audio.wav")
            let id = try await c.submitASR(signedURL: signed, durationSeconds: duration, byteCount: 2_147_483_648)
            XCTAssertEqual(id, "task-boundary")
            let transcript = try await c.fetchNormalizedTranscript(resultURL: URL(string: "https://results.aliyuncs.com/synthetic")!, durationSeconds: duration)
            XCTAssertEqual(transcript.durationSeconds, duration)
            XCTAssertEqual(transcript.sentences[0].endTime, Int64(duration * 1000))
        }
        let mock = CloudMock([]); let c = try client(mock)
        let signed = try c.signedGETURL(objectKey: "会议/s/t/audio.wav")
        do { _ = try await c.submitASR(signedURL: signed, durationSeconds: 43_201, byteCount: 100); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudError, .limitsExceeded) }
        do { _ = try await c.submitASR(signedURL: signed, durationSeconds: 43_200, byteCount: 2_147_483_649); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudError, .limitsExceeded) }
        do { _ = try await c.fetchNormalizedTranscript(resultURL: URL(string: "https://results.aliyuncs.com/synthetic")!, durationSeconds: 43_201); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudError, .invalidInput) }
        let requests = await mock.captured(); XCTAssertTrue(requests.isEmpty)
    }
    func testSafeErrorsAndNoRetryAndLimits() async throws {
        let mock = CloudMock([]); let c = try client(mock)
        do { _ = try await c.pollASR(taskID: "task"); XCTFail() } catch { XCTAssertEqual(error as? RecorderCloudError, .transport); XCTAssertFalse(String(describing: error).contains("SECRET")) }
        let requests = await mock.captured(); XCTAssertEqual(requests.count, 1)
        for url in ["http://results.aliyuncs.com/a", "https://results.aliyuncs.com.evil.org/a", "https://test@results.aliyuncs.com/a", "https://127.0.0.1/a", "https://results.aliyuncs.com:443/a"] {
            do { _ = try await c.fetchNormalizedTranscript(resultURL: URL(string: url)!, durationSeconds: 1); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
        }
        do { _ = try await c.submitASR(signedURL: URL(string: "https://evil.org")!, durationSeconds: 7201, byteCount: 10); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
        do { _ = try await c.submitASR(signedURL: URL(string: "https://evil.org")!, durationSeconds: 1, byteCount: 2_147_483_649); XCTFail() } catch { XCTAssertTrue(error is RecorderCloudError) }
    }
}
