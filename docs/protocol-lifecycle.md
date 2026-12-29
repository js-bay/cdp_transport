# Protocol and Lifecycle Contract

## HTTP discovery endpoints

The server binds loopback (`127.0.0.1`) only and serves:

- `GET /json/version` — returns JSON metadata configured via `setVersionInfo()` (all string fields JSON-escaped).
- `GET /json` and `GET /json/list` — returns `[]` before `setDiscoveryTarget()`, or a single-element target array with `description`, `devtoolsFrontendUrl`, `id`, `title`, `type`, `url`, and `webSocketDebuggerUrl` (all JSON-escaped, no fixed length cap).
- `GET /json/protocol` — returns the borrowed JSON slice supplied to `setProtocolJson()` (defaults to `{}`).
- Any WebSocket upgrade (`Upgrade: websocket`) switches to RFC 6455 text framing for that session.
- Unknown HTTP routes return `404 Not Found`; malformed requests return `400 Bad Request`; exceeding session capacity returns `503 Service Unavailable`.

## Ownership and shutdown

- `Transport.init` and `Transport.initWithOptions` return an owned heap allocation.
- `deinit()` called **outside** an event callback signals shutdown, wakes workers, waits for the accept thread and every session worker thread to exit, closes sockets, and frees the allocation before returning.
- `deinit()` called **inside** an event callback (re-entrant teardown) signals shutdown and returns immediately; the final exiting worker frees the allocation once all callbacks have unwound. The allocator and event handler context must remain valid until that deferred release finishes.
- `event.payload` is borrowed and valid only until `EventHandler` returns.
- `setProtocolJson` and `setVersionInfo` borrow caller-owned slices that must outlive the transport.
- `setDiscoveryTarget` duplicates all target strings internally.

## Backpressure and tracked delivery

- Outbound queues are bounded by `max_backlog_bytes` (clamped to `max_message_bytes`) and `max_queued_frames` (`256`).
- `sendTrackedText(session, text, token)` (nonzero `token`) notifies the delivery observer registered via `setDeliveryObserver` **exactly once** upon wire write, write failure, or frame drop on session close.
- No delivery callback runs after `deinit()` begins or re-entrantly during teardown.
- Setting the delivery observer to `null` waits for any currently executing observer callback to return (except when called from inside that callback itself).
