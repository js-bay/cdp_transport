# Protocol and Lifecycle Contract

## HTTP discovery endpoints

The server binds loopback (`127.0.0.1`) only and serves:

- `GET /json/version` — returns JSON metadata configured via `setVersionInfo()` (all string fields JSON-escaped).
- `GET /json` and `GET /json/list` — returns `[]` before `setDiscoveryTarget()`, or a single-element target array with `description`, `devtoolsFrontendUrl`, `id`, `title`, `type`, `url`, and `webSocketDebuggerUrl` (all JSON-escaped, no fixed length cap; target IDs in URL paths are RFC 3986 percent-encoded and percent-decoded on upgrade).
- `GET /json/protocol` — returns the borrowed JSON slice supplied to `setProtocolJson()` (defaults to `{}`).
- Any WebSocket upgrade (`Upgrade: websocket`) switches to RFC 6455 text framing for that session, including fragmented text messages (with interleaved control frames) bounded by cumulative `max_message_bytes`.
- Unknown HTTP routes return `404 Not Found`; malformed requests (including invalid percent-encoding in the upgrade path) return `400 Bad Request`; exceeding session capacity returns `503 Service Unavailable`.

## Ownership and shutdown

- `Transport.init` and `Transport.initWithOptions` return an owned heap allocation.
- `deinit()` called **outside** an active transport callback (`EventHandler` or delivery observer) signals shutdown, wakes workers, waits for the accept thread, every session worker thread, and every active callback lease to exit, closes sockets, and frees the allocation before returning.
- `deinit()` called **inside** an active transport callback (`EventHandler` or delivery observer) on the same transport (re-entrant teardown) signals shutdown and returns immediately; the final exiting worker or callback lease frees the allocation once all callbacks have unwound. The allocator and callback contexts must remain valid until that deferred release finishes.
- `event.payload` is borrowed and valid only until `EventHandler` returns.
- `setProtocolJson` and `setVersionInfo` borrow caller-owned slices that must outlive the transport. Updates are synchronized with HTTP discovery handlers via an internal config lock.
- `setDiscoveryTarget` duplicates all target strings internally and swaps them under the config lock.

## Backpressure and tracked delivery

- Outbound queues are bounded by `max_backlog_bytes` (clamped to `max_message_bytes`) and `max_queued_frames` (`256`).
- `sendTrackedText(session, text, token)` (nonzero `token`) notifies the delivery observer registered via `setDeliveryObserver` **exactly once** upon wire write, write failure, or frame drop on session close. On `TransportInterface`, calling `sendTrackedText` with a nonzero `token` on a backend without tracked-delivery support returns `false` instead of falling back to an untracked send.
- No delivery callback runs after `deinit()` begins or re-entrantly during teardown.
- Delivery observer callbacks are invoked without holding the internal delivery mutex.
- Setting the delivery observer to `null` waits for all currently executing observer callbacks across other threads to return (except when called from inside a delivery observer callback for this transport itself).
