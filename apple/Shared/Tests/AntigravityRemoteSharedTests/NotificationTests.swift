import Foundation
import Testing
import AntigravityRemoteShared

private let barkJSON = #"{"enabled":true,"serverUrl":"https://bark.example","deviceKey":"example-key","group":"Antigravity","sound":"minuet","notifyOnApproval":true,"notifyOnTaskStopped":false,"notifyOnQuestion":true,"notifyOnError":false}"#
private let settingsJSON = #"{"bark":\#(barkJSON)}"#
private let normalizedSettingsJSON = settingsJSON.replacingOccurrences(of: "Antigravity", with: "Normalized")
private let invalidSettingsJSON = #"{"error":{"code":"INVALID_REQUEST","message":"Device key required"}}"#
private let rejectedPushJSON = #"{"ok":false,"error":"Bark rejected the push"}"#

@Test func notificationModelRoundTrips() throws {
    let bark = BarkNotificationConfig(
        enabled: true, serverUrl: "https://bark.example", deviceKey: "example-key",
        group: "Antigravity", sound: "minuet", notifyOnApproval: true,
        notifyOnTaskStopped: false, notifyOnQuestion: true, notifyOnError: false
    )
    #expect(try fixture(BarkNotificationConfig.self, barkJSON) == bark)
    #expect(try fixture(NotificationSettings.self, settingsJSON) == NotificationSettings(bark: bark))
    #expect(try fixture(NotificationTestResult.self, #"{"ok":true}"#) == NotificationTestResult(ok: true, error: nil))
    #expect(try fixture(NotificationTestResult.self, #"{"ok":true,"error":null}"#) == NotificationTestResult(ok: true, error: nil))
    #expect(try fixture(NotificationTestResult.self, rejectedPushJSON) ==
            NotificationTestResult(ok: false, error: "Bark rejected the push"))
}

@Test func notificationClientEndpoints() async throws {
    let settings = try fixture(NotificationSettings.self, settingsJSON)
    let normalized = try fixture(NotificationSettings.self, normalizedSettingsJSON)
    let mock = MockHTTP { request in
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "X-Protocol-Version") == "1")
        switch (request.httpMethod, request.url?.path) {
        case ("GET", "/api/v1/notifications"):
            #expect(request.httpBody == nil)
            return (200, settingsJSON)
        case ("PUT", "/api/v1/notifications"):
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try #require(request.httpBody)
            #expect(try JSONDecoder().decode(NotificationSettings.self, from: body) == settings)
            return (200, normalizedSettingsJSON)
        case ("POST", "/api/v1/notifications/test"):
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.httpBody == Data("{}".utf8))
            return (200, #"{"ok":true}"#)
        default:
            Issue.record("Unexpected notification request")
            return (404, "{}")
        }
    }
    let client = LanBridgeClient(profile: testProfile, httpTransport: mock)
    #expect(try await client.fetchNotificationSettings() == settings)
    #expect(try await client.updateNotificationSettings(settings) == normalized)
    #expect(try await client.sendTestNotification() == NotificationTestResult(ok: true, error: nil))
    #expect(await mock.requests.map(\.httpMethod) == ["GET", "PUT", "POST"])
}

@Test func notificationClientErrors() async throws {
    let settings = try fixture(NotificationSettings.self, settingsJSON)
    let mock = MockHTTP { request in
        switch request.httpMethod {
        case "GET": return (401, "{}")
        case "PUT": return (400, invalidSettingsJSON)
        default: return (200, rejectedPushJSON)
        }
    }
    let client = LanBridgeClient(profile: testProfile, httpTransport: mock)
    await #expect(throws: BridgeClientError.unauthorized) { try await client.fetchNotificationSettings() }
    await #expect(throws: BridgeClientError.invalidRequest("Device key required")) {
        try await client.updateNotificationSettings(settings)
    }
    #expect(try await client.sendTestNotification() == NotificationTestResult(ok: false, error: "Bark rejected the push"))
    #expect(await mock.requests.count == 3)
}

@MainActor @Test func notificationStoreRefreshAndSave() async throws {
    let settings = try fixture(NotificationSettings.self, settingsJSON)
    let normalized = try fixture(NotificationSettings.self, normalizedSettingsJSON)
    let http = MockHTTP { request in
        switch (request.httpMethod, request.url?.path) {
        case ("GET", "/api/v1/status"):
            return (200, #"{"mode":"desk","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":0}"#)
        case ("GET", "/api/v1/approvals"): return (200, #"{"approvals":[]}"#)
        case ("GET", "/api/v1/conversations"): return (200, #"{"conversations":[]}"#)
        case ("GET", "/api/v1/rules"): return (200, rulesJSON)
        case ("GET", "/api/v1/devices"): return (200, #"{"devices":[]}"#)
        case ("GET", "/api/v1/notifications"): return (200, settingsJSON)
        case ("PUT", "/api/v1/notifications"): return (200, normalizedSettingsJSON)
        case ("POST", "/api/v1/notifications/test"): return (200, #"{"ok":true}"#)
        default: return (404, "{}")
        }
    }
    let store = makeNotificationStore(http)
    store.connect(profile: testProfile)
    defer { store.disconnect() }

    await store.refreshAll()
    #expect(store.notificationSettings == settings)
    #expect(store.lastError == nil)
    #expect(await store.saveNotificationSettings(settings))
    #expect(store.notificationSettings == normalized)
    #expect(await store.sendTestNotification() == NotificationTestResult(ok: true, error: nil))
    await store.refreshNotificationSettings()
    #expect(store.notificationSettings == settings)

    var otherHost = testProfile
    otherHost.id = "other"
    store.connect(profile: otherHost)
    #expect(store.notificationSettings == nil)
    await store.refreshNotificationSettings()
    #expect(store.notificationSettings == settings)
    store.disconnect()
    #expect(store.notificationSettings == nil)
    let requestCount = await http.requests.count
    await store.refreshNotificationSettings()
    #expect(!(await store.saveNotificationSettings(settings)))
    #expect(await store.sendTestNotification() == NotificationTestResult(ok: false, error: "Not connected"))
    #expect(store.notificationSettings == nil && store.lastError == nil)
    #expect(await http.requests.count == requestCount)
}

@MainActor @Test func notificationStorePreservesSettingsAndErrorsOnFailure() async throws {
    let settings = try fixture(NotificationSettings.self, settingsJSON)
    let normalized = try fixture(NotificationSettings.self, normalizedSettingsJSON)
    let http = MockHTTP { request in
        switch (request.httpMethod, request.url?.path) {
        case ("GET", "/api/v1/notifications"):
            return (404, #"{"error":{"code":"NOT_FOUND","message":"Settings unavailable"}}"#)
        case ("PUT", "/api/v1/notifications"): return (400, invalidSettingsJSON)
        case ("POST", "/api/v1/notifications/test"): return (200, rejectedPushJSON)
        default: return (404, "{}")
        }
    }
    let store = makeNotificationStore(http)
    store.connect(profile: testProfile)
    defer { store.disconnect() }

    store.notificationSettings = settings
    await store.refreshNotificationSettings()
    #expect(store.notificationSettings == settings)
    #expect(store.lastError == "Settings unavailable")

    #expect(!(await store.saveNotificationSettings(normalized)))
    #expect(store.notificationSettings == settings)
    #expect(store.lastError == "Device key required")
    #expect(await store.sendTestNotification() == NotificationTestResult(ok: false, error: "Bark rejected the push"))
    #expect(store.lastError == "Device key required")
}

@MainActor @Test func notificationRefreshIgnoresResponseStartedBeforeSave() async throws {
    let gate = AsyncStream<Void>.makeStream()
    let settings = try fixture(NotificationSettings.self, settingsJSON)
    let normalized = try fixture(NotificationSettings.self, normalizedSettingsJSON)
    let http = MockHTTP { request in
        if request.httpMethod == "GET" {
            for await _ in gate.stream { break }
            return (200, settingsJSON)
        }
        return (200, normalizedSettingsJSON)
    }
    let store = makeNotificationStore(http)
    store.connect(profile: testProfile)
    let refresh = Task { await store.refreshNotificationSettings() }
    defer {
        gate.continuation.finish()
        store.disconnect()
    }
    try await eventually { await http.requests.contains { $0.httpMethod == "GET" } }
    #expect(await store.saveNotificationSettings(settings))
    gate.continuation.finish()
    await refresh.value
    #expect(store.notificationSettings == normalized)
}

@MainActor @Test func notificationStoreTranslatesThrownTestErrors() async throws {
    let decodingError: String
    do {
        _ = try JSONDecoder().decode(NotificationTestResult.self, from: Data("{}".utf8))
        Issue.record("Expected a missing ok field to fail decoding")
        return
    } catch {
        decodingError = error.localizedDescription
    }
    for (status, body, expectedError) in [
        (400, invalidSettingsJSON, BridgeClientError.invalidRequest("Device key required").localizedDescription),
        (200, "{}", decodingError)
    ] {
        let http = MockHTTP { _ in (status, body) }
        let store = makeNotificationStore(http)
        store.connect(profile: testProfile)
        defer { store.disconnect() }
        #expect(await store.sendTestNotification() == NotificationTestResult(ok: false, error: expectedError))
        #expect(store.lastError == nil)
    }
}

@MainActor @Test func notificationRefreshIgnoresOldHostResponse() async throws {
    let gate = AsyncStream<Void>.makeStream()
    let normalized = try fixture(NotificationSettings.self, normalizedSettingsJSON)
    let http = MockHTTP { request in
        if request.url?.host == testProfile.lanHost {
            for await _ in gate.stream { break }
            return (200, settingsJSON)
        }
        return (200, normalizedSettingsJSON)
    }
    let store = makeNotificationStore(http)
    store.connect(profile: testProfile)
    let oldRefresh = Task { await store.refreshNotificationSettings() }
    defer {
        gate.continuation.finish()
        store.disconnect()
    }
    try await eventually { await http.requests.contains { $0.url?.path == "/api/v1/notifications" } }
    var otherHost = testProfile
    otherHost.id = "other"
    otherHost.lanHost = "other.local"
    store.connect(profile: otherHost)
    await store.refreshNotificationSettings()
    gate.continuation.finish()
    await oldRefresh.value
    #expect(store.notificationSettings == normalized)
}

@MainActor private func makeNotificationStore(_ http: MockHTTP) -> ApprovalStore {
    ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { profile, platform in
        LanBridgeClient(profile: profile, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
}
