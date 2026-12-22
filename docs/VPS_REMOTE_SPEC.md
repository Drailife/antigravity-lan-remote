# VPS_REMOTE_SPEC.md — Scheme B (VPS Reverse Tunnel + Isolated Remote Listener) Contract

This specification defines the exact contract, file ownership, security invariants, and verification strategy for adding first-class VPS remote connectivity (Scheme B1: VPS Caddy HTTPS/WSS with Let's Encrypt IP/domain cert -> SSH reverse tunnel -> Mac isolated `remote` listener) to `antigravity-lan-remote`.

---

## 1. File Ownership Boundaries

### READ-ONLY (Owned by Antigravity — Codex MUST NOT modify)
- `docs/**`, `SPEC.md`, `AGENTS.md`, `README.md`
- `plugin/plugin.json`, `plugin/hooks.json`, `plugin/mcp_config.json`, `plugin/rules/AGENTS.md`
- `plugin/sidecars/lan-bridge/src/ui/**`
- `apple/project.yml`, `apple/iOSApp/**`, `apple/WatchApp/**`, `apple/WatchComplications/**`
- `scripts/**`

### Codex-Owned Files
1. **Mac Sidecar & Tests (Node.js ESM, zero external npm dependencies)**:
   - `plugin/sidecars/lan-bridge/src/server.mjs`
   - `plugin/sidecars/lan-bridge/test/*.test.mjs` (may add a focused `remote-proxy.test.mjs` and/or update `access.test.mjs`)
2. **Apple Shared Swift Package & Tests (Swift 6 strict concurrency)**:
   - `apple/Shared/Sources/AntigravityRemoteShared/Models.swift`
   - `apple/Shared/Sources/AntigravityRemoteShared/Transports.swift`
   - `apple/Shared/Sources/AntigravityRemoteShared/LanBridgeClient.swift`
   - `apple/Shared/Sources/AntigravityRemoteShared/EventConnection.swift`
   - `apple/Shared/Tests/AntigravityRemoteSharedTests/*.swift`

---

## 2. Part A: Mac Sidecar Isolated `remote` Listener (`server.mjs`)

### 2.1 Configuration & Activation
Support an optional fourth listener role `kind = 'remote'` (in addition to `'ipc'`, `'lan'`, `'aux'`).

Configuration resolution order (highest priority first):
1. Explicit `options` passed to `new Bridge(options)` / `startBridge(options)`:
   - `remoteProxyHost` (default `'127.0.0.1'`)
   - `remoteProxyPort` (number; `0` allowed in tests; `null`/`undefined`/empty disables the listener)
   - `remoteProxySecret` (optional non-empty string)
   - `remotePublicOrigin` (optional string, e.g. `'https://203.0.113.10'`)
2. Environment variables (only if `options.remoteProxyPort === undefined`):
   - `AGY_REMOTE_PROXY_HOST` (default `'127.0.0.1'`)
   - `AGY_REMOTE_PROXY_PORT` (integer `0..65535`; unset or empty disables unless file config enables)
   - `AGY_REMOTE_PROXY_SECRET`
   - `AGY_REMOTE_PUBLIC_ORIGIN`
3. Persisted config file `join(this.dataDir, 'remote-proxy.json')` (read ONLY when `options.remoteProxyPort === undefined` and `process.env.AGY_REMOTE_PROXY_PORT === undefined`):
   ```json
   {
     "enabled": true,
     "host": "127.0.0.1",
     "port": 18766,
     "secret": "<random-64-hex>",
     "publicOrigin": "https://203.0.113.10"
   }
   ```
   - When `enabled !== true` or `port` is invalid/missing, do not start the remote listener.
   - Invalid port (`!Number.isSafeInteger(port) || port < 0 || port > 65535`) throws a clear error on startup.

Runtime & overview reporting:
- Store `this.remoteProxyPort` (`number | null`, default `null`).
- Include `remoteProxyPort: this.remoteProxyPort` in `this.runtime` (`runtime.json`) and in `GET /api/v1/local/overview`.
- Never include `remoteProxySecret` in `runtime.json`, `overview`, logs, or any HTTP/WS response.

### 2.2 Security Invariants on `kind === 'remote'` (Non-Negotiable)
Pass `kind` (`'ipc' | 'lan' | 'aux' | 'remote'`) explicitly into BOTH `this.handle(req, res, kind)` and `this.connect(req, socket, head, kind)`.

When `kind === 'remote'`:
1. **No Loopback Admin Escalation**:
   - NEVER grant `isLocalAdmin: true`, regardless of `req.socket.remoteAddress` (`127.0.0.1`), `Host` header (`localhost`, `127.0.0.1`, `[::1]`), or forwarded headers (`X-Forwarded-*`).
2. **Optional Tunnel Secret Verification**:
   - If `this.remoteProxySecret` is configured (non-empty string), EVERY HTTP request and WebSocket upgrade MUST include `x-remote-proxy-secret` matching `this.remoteProxySecret` via `sameSecret(...)`; otherwise immediately reject with `403 FORBIDDEN_NETWORK`.
3. **Origin Verification**:
   - Absent `Origin` header (native iOS/watchOS client) is allowed.
   - If `Origin` header is present, allow ONLY when `this.remotePublicOrigin` is configured and `req.headers.origin === this.remotePublicOrigin`; otherwise immediately reject with `403 FORBIDDEN_NETWORK`.
4. **Blocked HTTP Routes (fail-closed `403 FORBIDDEN_NETWORK` before body read)**:
   - `/api/v1/local/*`
   - `/internal/*`
   - Static UI assets (`/`, `/ui/*`)
   - `POST /api/v1/pair`
5. **No Unauthenticated Metadata Leakage**:
   - On `kind === 'remote'`, `GET /api/v1/health` MUST require valid `Authorization: Bearer <deviceToken>` (returns `401 UNAUTHORIZED` if missing/invalid).
   - All remaining `/api/v1/*` routes require valid `Authorization: Bearer <deviceToken>` (`isLocalAdmin: false`) and run through the existing device-authenticated `this.api(...)` router.
6. **WebSocket `/ws` Restrictions**:
   - Reject query-string tickets (`?ticket=...`) with `403 FORBIDDEN_NETWORK`.
   - Accept `Authorization: Bearer <deviceToken>` OR `Sec-WebSocket-Protocol` ticket (`agyremote.v1` + `agyremote.ticket.<ticket>`).
   - Reject any ticket/identity with `actor.isLocalAdmin === true` or missing `actor.deviceId` with `403 FORBIDDEN_NETWORK`.
7. **Existing `lan` / `aux` / `ipc` listeners**:
   - Behavior and all existing tests MUST remain 100% intact with zero regression.

---

## 3. Part B: Apple Shared Swift Package (`apple/Shared`)

### 3.1 Models (`Models.swift`)
Add backward-compatible types and optional fields on `HostProfile`:

```swift
public struct RemoteEndpoint: Codable, Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var tlsFingerprint: String?

    public init(host: String, port: Int = 443, tlsFingerprint: String? = nil) {
        self.host = host
        self.port = port
        self.tlsFingerprint = tlsFingerprint
    }
}

public enum ConnectionPreference: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case auto
    case remoteFirst
    case remoteOnly
}

public struct BridgeEndpoint: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var useTLS: Bool
    public var tlsFingerprint: String?
    public var isRemote: Bool

    public init(host: String, port: Int, useTLS: Bool, tlsFingerprint: String? = nil, isRemote: Bool = false) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.tlsFingerprint = tlsFingerprint
        self.isRemote = isRemote
    }
}
```

Add optional properties to `HostProfile` (with default `nil` in `init` so existing callers and previously encoded JSON decode seamlessly):
- `public var remoteEndpoint: RemoteEndpoint?`
- `public var connectionPreference: ConnectionPreference?`
- Computed helper: `public var effectiveConnectionPreference: ConnectionPreference { connectionPreference ?? .auto }`

### 3.2 Endpoint Resolution, Fallback & Security Invariants (`LanBridgeClient.swift`, `EventConnection.swift`)
1. **Candidate Endpoint List** (`orderedEndpoints()`):
   - `lan`: `BridgeEndpoint(host: profile.lanHost, port: profile.port, useTLS: profile.useTLS, tlsFingerprint: profile.tlsFingerprint, isRemote: false)` (when `!profile.lanHost.isEmpty`).
   - `tailscale`: `BridgeEndpoint(host: ts, port: profile.port, useTLS: profile.useTLS, tlsFingerprint: profile.tlsFingerprint, isRemote: false)` (when non-empty and `ts != profile.lanHost`).
   - `remote`: `BridgeEndpoint(host: r.host, port: r.port, useTLS: true, tlsFingerprint: r.tlsFingerprint, isRemote: true)` (ALWAYS `useTLS: true`; only when `r.host` is non-empty).
   - Ordering by `profile.effectiveConnectionPreference`:
     - `.remoteOnly`: `[remote]` when `remote != nil`, else `[lan, tailscale]`.
     - `.remoteFirst`: `[remote]` + TLS-only local endpoints (`lan`/`tailscale` ONLY if `profile.useTLS == true`), never downgrading from TLS to plaintext HTTP!
     - `.auto`: `[lan, tailscale, remote]` (deduplicated).
2. **Initial Active Endpoint**:
   - `LanBridgeClient.init` sets initial active `BridgeEndpoint` to the first element of `orderedEndpoints()` (falling back to the `lan` endpoint if empty).
   - Keep `public func activeEndpointHost() -> String` returning the active endpoint's `host` for backward compatibility.
   - Add `public func activeEndpoint() -> BridgeEndpoint` returning the full active endpoint.
3. **Per-Endpoint TLS Pinning & Transport Selection**:
   - When `httpTransport` / `wsTransportFactory` are NOT injected (production path), create/cache transports per `endpoint.tlsFingerprint`:
     - `remoteEndpoint` with `tlsFingerprint == nil` uses `SessionHTTP(pin: nil)` / `SessionWebSocket(pin: nil)` (standard system CA trust for Let's Encrypt).
     - Endpoints with `tlsFingerprint != nil` enforce certificate pinning via `SessionHTTP(pin:)` / `SessionWebSocket(pin:)`.
   - When custom `httpTransport` or `wsTransportFactory` ARE injected (unit tests), continue using the injected transports directly so existing tests work unchanged.
   - `authenticatedRequest(endpoint: BridgeEndpoint, path: ..., query: ..., webSocket: ...)` builds the URL using `endpoint.host`, `endpoint.port`, `endpoint.useTLS`, and checks `endpoint.tlsFingerprint != nil && !endpoint.useTLS` -> `.certificatePinMismatch`.
4. **No Duplicate Side-Effecting Writes on Fallback**:
   - In `LanBridgeClient.data(_ method: ...)`: ONLY automatically retry onto the next fallback endpoint when `method == "GET"` and error is `BridgeClientError.network` (never auto-retry `POST` / `PUT` / `DELETE` across endpoints, and never fallback on `unauthorized`, `forbiddenNetwork`, or `certificatePinMismatch`).
5. **WebSocket Multi-Hop Fallback & Transient Gateway Recovery (`EventConnection.swift`, `Transports.swift`)**:
   - Walk through all endpoints in `orderedEndpoints()` via `fallback(after: currentEndpoint)` (cycling back to `orderedEndpoints().first` when exhausted).
   - In `Transports.swift` (`BridgeClientError.response(status:data:)`):
     - Treat HTTP `502`, `504`, and `503` (ONLY when `detail?.code != "AGENTAPI_UNAVAILABLE"`) as `BridgeClientError.network(message)` so `EventConnection` automatically backs off and reconnects across brief VPS reverse-proxy/tunnel restarts!
     - Keep `503` with `detail?.code == "AGENTAPI_UNAVAILABLE"` returning `.agentApiUnavailable(message)`.
6. **Remote Connection Test Helper**:
   - Add a static helper on `LanBridgeClient` for Settings UI to verify a `RemoteEndpoint` before/after saving:
     ```swift
     public static func testRemoteStatus(
         endpoint: RemoteEndpoint,
         deviceToken: String,
         platform: String = "ios",
         httpTransport: (any HTTPTransport)? = nil
     ) async throws -> BridgeStatus
     ```
     Calls `GET https://<endpoint.host>:<endpoint.port>/api/v1/status` with `Authorization: Bearer <deviceToken>` using `httpTransport ?? SessionHTTP(pin: endpoint.tlsFingerprint)`.

---

## 4. Verification Strategy

- **Mac Sidecar Tests** (Codex & Antigravity):
  ```bash
  ./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs
  ```
  Must cover:
  - Remote listener rejects `/api/v1/local/*`, `/internal/*`, `/`, `/ui/index.html`, `POST /api/v1/pair`, even when `remoteAddress` is `127.0.0.1` and `Host: localhost`!
  - Remote listener rejects unauthenticated `GET /api/v1/health` with `401`.
  - Remote listener enforces `x-remote-proxy-secret` when configured (`403` on missing/wrong secret, `200` with valid secret + Bearer token).
  - Remote listener enforces `Origin` check (`Origin` absent allowed, matching `remotePublicOrigin` allowed, mismatched `Origin` rejected with `403`).
  - Remote listener `/ws` rejects `?ticket=...` and admin tickets with `403`, allows Bearer token and device-scoped protocol ticket.
  - Persisted `remote-proxy.json` loading and omission of `secret` from `runtime.json` / `overview`.
  - Zero regressions in all existing 28 tests.

- **Apple Shared Tests** (Codex may run `swift test` in `apple/Shared` if sandbox allows; Antigravity ALWAYS runs host `swift test` + `xcodebuild` verification):
  - Backward-compatible JSON decoding of legacy `HostProfile` without `remoteEndpoint` / `connectionPreference`.
  - Endpoint ordering for `.auto`, `.remoteFirst` (verifying no TLS -> plaintext LAN downgrade), and `.remoteOnly`.
  - Multi-endpoint fallback across different ports (`18765` HTTP -> `443` HTTPS) on `GET` and `/ws`.
  - Non-retry of `POST` across fallback endpoints.
  - `502`/`504`/generic `503` mapped to `.network` (reconnectable), while `503 AGENTAPI_UNAVAILABLE` stays `.agentApiUnavailable`.
  - `LanBridgeClient.testRemoteStatus` sends HTTPS `GET /api/v1/status` with Bearer token.
