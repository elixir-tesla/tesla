# HTTP timeout investigation

Tracking <https://github.com/elixir-tesla/tesla/issues/151>.

Which timeout guarantees can callers rely on when they switch HTTP adapters?

For buffered requests, `{Tesla.Middleware.Timeout, timeout: ms}` limits how long
the caller waits for downstream work. A shorter native timer can still end the
request first. No native option in the comparison has the same scope across all
adapters and Req.

**Open question.** How can a caller allow a [slow direct Hackney
request](#direct-hackney-requests) to finish without changing another
request's receive limit? On Hackney 4.15, [overlapping HTTP/2
streams](#concurrent-hackney-http2-streams) can affect each other's timers
when they share a connection.

[Work queue](#work-queue) · [Code paths](#code-paths) ·
[Support matrix](#support-matrix) · [Configuration](#configuration-reference) ·
[Measurements](#measured-behavior) · [Verification](#verification) ·
[Dependency sources](#dependency-sources)

## Work queue

A checked item records an observation. Open items describe the next test or
decision. Link the regression test when a finding becomes permanent coverage.

### Hackney and the caller deadline

- [x] Confirm that the default 5,000 ms receive limit can end a direct request
  before a 10,000 ms middleware timeout on Hackney 1.23 and 4.15. See the
  [direct request comparison](#direct-hackney-requests).
- [x] Compare the middleware wait with an explicit `:recv_timeout` on a
  [direct connection](#direct-hackney-requests).
- [x] Compare overlapping HTTP/2 streams on the same TLS connection with
  different receive limits. Check a second request with no explicit limit,
  both with and without timeout middleware.
- [ ] Extend the [Hackney tests](../test/tesla/adapter/hackney_test.exs#L60-L68)
  to cover the direct request, explicit client and per-request overrides,
  and a later request on the same named pool.
- [ ] Add a regression test for overlapping streams. With A's explicit
  `recv_timeout: 160`, a 360 ms pause must time out whether B has middleware
  or uses the defaults. Verify the same connection and distinct stream IDs.
- [ ] Evaluate any change to implicit receive limits against the direct,
  sequential and concurrent cases. Keep mixed explicit limits as a separate
  control for the underlying client's behavior.

### Adapter behavior

- [x] Compare [slow headers](#incomplete-http11-headers), steady bodies,
  stalled bodies, pool contention and TLS setup.
- [x] Check [retry](#retry-boundaries) and [redirect](#redirect-boundaries)
  order independently. Verify that both requests reach the peer.
- [ ] Preserve ownership of delayed
  [Mint and Finch response streams](#streams-after-the-middleware-returns)
  when the middleware task exits. Verify full consumption, early halt and
  cleanup. Keep Gun's explicit `reply_to` behavior covered.
- [ ] Update [Finch option documentation](../lib/tesla/adapter/finch.ex#L81-L88)
  for the [HTTP/2 version change](#http2-and-the-finch-version-boundary) and the
  [streaming wait during checkout](#finch-streaming-during-checkout).
- [ ] Document how
  [Gun and Mint defaults](#native-defaults-under-a-longer-deadline)
  can end a request before the caller deadline. Decide separately whether
  changing implicit defaults is compatible with existing clients.
- [ ] Decide how to distinguish a
  [downstream timeout exit](#identifying-the-expired-timer)
  from expiration of the middleware's own wait. Check existing error matches
  before changing a return value.

### Remaining experiments

- [ ] Delay DNS resolution, TCP establishment, HTTP CONNECT and TLS separately.
  Then delay consecutive stages to detect a budget restarting at each stage.
- [ ] Block a socket write and exhaust an HTTP/2 upload window independently.
  Check elapsed time, bytes accepted and the response when the server replies
  before upload completion.
- [ ] Compare slow consumers with slow peers, including Req `into: :self` and
  Hackney `async: true`. Check which process owns each outstanding read.
- [ ] Verify socket and pool eviction, keepalive and connection age under load.
  Record HTTP/3 separately if tested.

## Code paths

The code references use Tesla [`ef9091d`](https://github.com/elixir-tesla/tesla/commit/ef9091d323f8681a7f220b33198964a7f9239c1b)
(project version 1.23.0). Measurements were taken on 2026-12-27 with
Elixir 1.19.6 and OTP 28.5 with inets 9.6.2.

All durations are in milliseconds unless stated otherwise. ∞ means `:infinity`.

The [locked dependencies](../mix.lock) include Finch 0.25.0, Mint 1.12.1,
Hackney 4.15.0, Gun 2.9.0 and ibrowse 4.5.0. Separate runs used Hackney 1.23.0
and Finch 0.24.0. Req 0.7.5 is an external comparison client using Finch.
The [supported dependency ranges](../mix.exs#L66-L76) extend beyond the
versions measured here.

| Path | Where the timer is set or consumed | Existing tests |
| --- | --- | --- |
| Middleware | [`Tesla.run/2`](../lib/tesla.ex#L139-L147) passes the remaining stack to each middleware. [`Timeout.call/3`](../lib/tesla/middleware/timeout.ex#L44-L64) starts a task, waits for its result and shuts it down on timeout. | [Default, custom and task behavior](../test/tesla/middleware/timeout_test.exs#L92-L196) |
| Repeated requests | [`Retry`](../lib/tesla/middleware/retry.ex#L89-L120) and [`FollowRedirects`](../lib/tesla/middleware/follow_redirects.ex#L56-L104) invoke the rest of the stack again. A timeout below either runs again too. | [Retry](../test/tesla/middleware/retry_test.exs), [redirects](../test/tesla/middleware/follow_redirects_test.exs) |
| Hackney | [`request/2`](../lib/tesla/adapter/hackney.ex#L77-L85) merges adapter options. [`request/5`](../lib/tesla/adapter/hackney.ex#L100-L105) passes them to Hackney. An omitted `:recv_timeout` leaves the receive limit to Hackney. | [Explicit receive timeout](../test/tesla/adapter/hackney_test.exs#L60-L68) |
| Httpc | [HTTP option list](../lib/tesla/adapter/httpc.ex#L21-L26) includes `:timeout` and `:connect_timeout`. [`handle/1`](../lib/tesla/adapter/httpc.ex#L115-L122) collapses failed connects to `:econnrefused`. | [Adapter](../test/tesla/adapter/httpc_test.exs), [profiles](../test/tesla/adapter/httpc_test/profile_test.exs) |
| Ibrowse | [`request/5`](../lib/tesla/adapter/ibrowse.ex#L98-L104) takes `:timeout` out of the option list and passes it as the final argument to `:ibrowse.send_req/6`. Connect and inactivity limits stay in the list. | [Adapter](../test/tesla/adapter/ibrowse_test.exs) |
| Gun | [Setup](../lib/tesla/adapter/gun.ex#L386-L419) waits for connection readiness. [Headers](../lib/tesla/adapter/gun.ex#L636-L665) and [body messages](../lib/tesla/adapter/gun.ex#L707-L725) have separate waits. [`reply_to/1`](../lib/tesla/adapter/gun.ex#L453-L465) routes delayed stream messages to the caller. | [Response wait](../test/tesla/adapter/gun_test.exs#L26-L33), [stream owner](../test/tesla/middleware/timeout_test.exs#L198-L222) |
| Mint | [`receive_message/2`](../lib/tesla/adapter/mint.ex#L387-L397) waits on a mailbox or socket. [`await_request_window/6`](../lib/tesla/adapter/mint.ex#L493-L501) also reads packets during HTTP/2 uploads. A [lazy response](../lib/tesla/adapter/mint.ex#L273-L315) retains the connection. | [Flow control](../test/tesla/adapter/mint_test.exs#L336), [stream read](../test/tesla/adapter/mint_test.exs#L1456-L1477) |
| Finch | [`call/2`](../lib/tesla/adapter/finch.ex#L98-L135) filters options and unwraps errors. [`stream/4`](../lib/tesla/adapter/finch.ex#L164-L220) starts a task and waits for its messages in the creating process. | [Header and stream waits](../test/tesla/adapter/finch_test.exs#L30-L122) |

### Option precedence

[`Tesla.Adapter.opts/3`](../lib/tesla/adapter.ex#L88-L93) merges defaults,
client adapter options, then request `opts[:adapter]`. Later keys win. The merge
is shallow. For example, a request supplying `transport_opts: [timeout: 160]`
replaces a client list containing both `:timeout` and `:send_timeout`.

[`Tesla.Middleware.Timeout`](../lib/tesla/middleware/timeout.ex#L47-L64) uses
its `:timeout` for the task wait. It leaves the adapter options unchanged.
For example, a 10,000 ms middleware timeout still allows Hackney's 5,000 ms
direct receive limit to expire. Conversely, a longer adapter wait cannot
extend the caller's deadline.

### Identifying the expired timer

`{:error, :timeout}` alone cannot identify the failing phase. In
[`Timeout.call/3`](../lib/tesla/middleware/timeout.ex#L55-L77), the catch
covers both `await` and
[re-raising a downstream exit](../lib/tesla/middleware/timeout.ex#L83-L89).
This example returned immediately with the same error as an elapsed deadline.

```elixir
client =
  Tesla.client([{Tesla.Middleware.Timeout, timeout: 1_000}], fn _ ->
    exit({:timeout, :child_call})
  end)

{:error, :timeout} = Tesla.get(client, "http://example.test/")
```

The adapter function performs no network I/O. The control `exit(:closed)`
propagated as an exit. Record both the error and the event that preceded it.

## Timeout definitions

These definitions describe the comparison criteria. Only the caller limit is
uniform across Tesla adapters at the tested revision. A new attempt restarts
per-attempt limits. Reused connections skip setup.

| Limit | Start | Stop | Reset rule |
| --- | --- | --- | --- |
| Caller deadline | Start waiting for the downstream task | Return or failure, including buffered body work inside that operation | Never. Includes pool, connect, upload, response and any nested retry or redirect waits |
| Pool wait | Request for shared capacity | Capacity granted | One budget per acquisition. A separate pool startup or stream queue can make native behavior differ |
| New connection ready | Start resolving a new endpoint | Connection usable for HTTP, including DNS, TCP, any proxy negotiation and TLS | One budget across stages. Timers reapplied at each stage are partial |
| Socket write | Start one blocked send | Socket accepts bytes or fails | Each send has its own allowance. Does not cover producing an upload or all protocol flow control |
| First headers only | Request sent | Complete final response headers | Never. A read timer that restarts on partial input or also applies to body reads is a different setting |
| Response total | Dispatch of a bodyless GET | End of response | Never. No pool, connect, middleware or retry time. Streaming uploads can overlap reads |
| Response idle | Begin awaiting the response | End of response | Restart on a parsed response event for this request, such as status, complete headers or body data. Raw fragments of a header field and unrelated traffic do not count |
| Stream read wait | Consumer requests the next item | Item, EOF or error | Each pull. A background transport can expire while the consumer is busy |
| Connection idle or age | Last activity, release or connection creation | Eviction, ping or drain | Policy for reusing resources. Does not bound a single HTTP request |

A 160 ms response inactivity limit should allow six pieces 60 ms apart. A 160 ms
caller deadline should interrupt the same transfer. An idle transport read and
an idle HTTP response agree in that fixture, but partial headers, socket
buffering, multiplexing and slow consumers distinguish them.

## Support matrix

For each buffered GET, compare start, stop, reset and scope against the
[timeout definitions](#timeout-definitions).

- **Exact** matches the defined timing on the specified path.
- **Partial** differs in at least one boundary. Renaming the option would
  change its meaning.
- **Wrapper** means Tesla enforces the limit through middleware.
- **No** means this client path has no independent control with that scope.

Error representations vary even for matching timers. The
[measurements](#measured-behavior) distinguish runtime observations from
the defaults and policies found in source.

| Client and path | Caller deadline | Pool wait | New connection ready | Response total | Response idle | First headers only |
| --- | --- | --- | --- | --- | --- | --- |
| Req 0.7.5, HTTP/1 | No | Partial `finch: [pool_timeout: ms]` | Partial `connect_options: [timeout: ms]` | Partial `:request_timeout` | Partial `:receive_timeout` per read | No |
| Req 0.7.5, HTTP/2 on Finch 0.25 | No | Partial pool readiness | Partial pool setup | Exact `:request_timeout` for a dispatched GET | Exact `:receive_timeout` per stream | No |
| Tesla Httpc | Wrapper | No | Partial `:connect_timeout` | Partial `:timeout` also bounds synchronous wait | No | No |
| Tesla Ibrowse | Wrapper | No | Partial `:connect_timeout` | Partial `:timeout` includes connection work | Partial `:inactivity_timeout` per connection | No |
| Tesla Hackney 1.23 | Wrapper | Exact `:checkout_timeout` for checkout | Partial `:connect_timeout` | No | Partial `:recv_timeout` per socket read | No |
| Tesla Hackney 4.15, HTTP/1 | Wrapper | Partial `:checkout_timeout` for admission and checkout | Partial `:connect_timeout` | No | Partial `:recv_timeout` per socket read | No |
| Tesla Hackney 4.15, HTTP/2 | Wrapper | Partial `:checkout_timeout` for shared capacity | Partial `:connect_timeout` | No | Partial `:recv_timeout` can change across concurrent streams | No |
| Tesla Gun 2.9 | Wrapper | No | Partial `:connect_timeout` for TCP | No | Partial `:timeout` per message wait | No |
| Tesla Mint | Wrapper | No | Partial `transport_opts: [timeout: ms]` | No | Partial `:timeout` per packet wait | No |
| Tesla Finch, HTTP/1 | Wrapper | Partial `:pool_timeout` | Partial configured on pool | Partial `:request_timeout` | Partial `:receive_timeout` per read | No |
| Tesla Finch, HTTP/2 on Finch 0.25 | Wrapper | Partial pool readiness | Partial configured on pool | Exact `:request_timeout` for a dispatched GET | Exact `:receive_timeout` per stream | No |
| Req or Tesla Finch, HTTP/2 on Finch 0.24 | Wrapper Tesla only | Partial pool readiness | Partial configured on pool | Exact `:receive_timeout` for a dispatched GET | No | No |

## Configuration reference

Tesla adapter settings go in `Tesla.client(middleware, {Adapter, options})` or
per request in `opts: [adapter: options]`. Per-request adapter values override
client adapter values. Middleware and adapter options named `:timeout` control
separate timers. Unless stated otherwise these are ordinary buffered HTTP paths
with no application overrides.

### Client options and defaults

The defaults below come from the [dependency sources](#dependency-sources)
and the Tesla code linked above. The [measurements](#measured-behavior)
identify the settings exercised at runtime.

| Client | Where to set it | Default in ms | What it actually controls |
| --- | --- | --- | --- |
| Tesla, any adapter | `{Tesla.Middleware.Timeout, timeout: ms}` | 1,000 when installed | Wait for the downstream task. Returns `{:error, :timeout}` on expiry. No timer from this middleware when omitted |
| Req | `connect_options: [timeout: ms]` | 5,000 effective with Finch 0.25 | Maps to Mint transport options via a Finch pool. Req documents 30,000, but the running default pool had 5,000 |
| Req | `finch: [pool_timeout: ms]` | 5,000 | Pool availability and HTTP/1 checkout. Top-level `:pool_timeout` is deprecated |
| Req | `receive_timeout: ms` or `finch: [receive_timeout: ms]` | 15,000 | Finch read or stream timer. HTTP/2 behavior changes at Finch 0.25 |
| Req | `request_timeout: ms` or `finch: [request_timeout: ms]` | ∞ | Finch response timer. Excludes retries and pool waits. HTTP/1 can report expiry late |
| Tesla Finch | `:pool_timeout` | 5,000 | Dynamic pool readiness and HTTP/1 connection checkout. A busy HTTP/1 pool can raise `RuntimeError` |
| Tesla Finch | `:receive_timeout` | 15,000 | Passed to Finch. In stream mode Tesla also times the wait for headers, including checkout, and each subsequent item |
| Tesla Finch | `:request_timeout` | ∞ | Passed to Finch. Effective on HTTP/2 from Finch 0.25. HTTP/1 checks time spent waiting for reads between calls |
| Tesla Finch | Finch pool `conn_opts: [transport_opts: [timeout: ms]]` | 5,000 | Connect on pool creation or new connection. Tesla does not forward a per-request `:connect_timeout` |
| Tesla Mint | `transport_opts: [timeout: ms]` | 30,000 | Transport connection attempt. Address family fallback can repeat it. TLS uses the transport timeout |
| Tesla Mint | `:timeout` | 2,000 | Active message or passive socket receive, including waiting for headers and subsequent packets. Can include HTTP/2 flow-control waits |
| Tesla Gun | `:connect_timeout` | ∞ | TCP connect after name resolution on Gun 2.9. The separate default `:gun.await_up/1` wait is 5,000 |
| Tesla Gun | `:timeout` | 1,000 | Wait for a Gun response, body message or next chunk. Distinct error atoms by stage |
| Tesla Gun | `:retry_timeout` | 5,000 | Pause between connection retries. Gun 2.9 defaults to five retries, with the first retry immediate |
| Tesla Hackney | `:connect_timeout` | 8,000 | Direct connection or pool dial. Can be reused for other stages. Also supplies the checkout default |
| Tesla Hackney | `:checkout_timeout` | `:connect_timeout` | Pool checkout. Hackney 4.15 can apply the value to host admission and stream capacity as well |
| Tesla Hackney 1.23 | `:recv_timeout` | 5,000 | Time allowed for a socket receive |
| Tesla Hackney 4.15 | `:recv_timeout` | Direct 5,000. Fresh ordinary pooled HTTP/1 connection ∞ | Pooled connections can retain the previous value. Prewarmed connections can begin at 5,000. Synchronous HTTP/2 streams share the value used to restart their timers |
| Tesla Httpc | `:timeout` | ∞ | OTP HTTP request timer and the synchronous caller's receive wait after submission. A new data chunk does not restart it |
| Tesla Httpc | `:connect_timeout` | `:timeout` | Connection setup. A shorter `:timeout` can still bound the synchronous call. Tesla maps `:failed_connect` to `:econnrefused` |
| Tesla Ibrowse | `:timeout` | 30,000 | Tesla passes the value as argument six of `:ibrowse.send_req/6`. Bounds the worker call, including connection and response |
| Tesla Ibrowse | `:connect_timeout` | `:timeout` | Connection setup. A separate total request limit still applies |
| Tesla Ibrowse | `:inactivity_timeout` | ∞ during request | Time without activity while waiting on the current connection. A separate idle setting applies when the connection is unused |

### Req and Finch precedence

- Req 0.7.5 rejects top-level `:timeout` and `:connect_timeout`. Use
  `connect_options: [timeout: ms]` for setup. Explicit
  `connect_options: [transport_opts: [timeout: ms]]` wins over the shortcut.
- Req rejects combining `:connect_options` with `:finch` at dispatch. Values
  inside `:finch` override corresponding top-level request options. The example
  below puts all settings under `:finch`.
- For an already named Finch pool, configure connection options when starting
  it. Use `finch: [name: MyFinch, pool_timeout: 500]` in Req or
  `{Tesla.Adapter.Finch, name: MyFinch, pool_timeout: 500}` in Tesla. A named
  Req pool rejects pool construction options supplied alongside `:name`.
- For protocol testing use a dedicated pool with `protocols: [:http2]`. In Finch
  0.25 a pool configured with `:http1` among its protocols uses the HTTP/1 pool
  implementation. Check the pool implementation before assuming the HTTP/2 timer
  behavior.

Example for Req 0.7.5 with a dynamically configured Finch pool.

```elixir
Req.new(
  finch: [
    conn_opts: [transport_opts: [timeout: 2_000]],
    pool_timeout: 500,
    receive_timeout: 5_000,
    request_timeout: 15_000
  ]
)
```

### Transport writes, proxies and protocol timers

These are source checks. A successful socket write only confirms local
acceptance. Native socket options depend on the transport and OTP. The
measurements below do not exercise upload saturation or proxy negotiation.

| Client | Configuration | Default in ms | Boundary or restriction |
| --- | --- | --- | --- |
| Req | `connect_options: [transport_opts: [send_timeout: ms]]` | 30,000 | Mint socket send. Alternative through `finch: [conn_opts: [transport_opts: [send_timeout: ms]]]` |
| Tesla Finch | Finch pool `conn_opts: [transport_opts: [send_timeout: ms]]` | 30,000 | Mint socket send at pool configuration. A top-level Tesla Finch adapter `:send_timeout` is filtered out |
| Tesla Mint | `transport_opts: [send_timeout: ms, send_timeout_close: true]` | 30,000 | Socket acceptance, including previously queued bytes. `:send_timeout_close` is a boolean, default true |
| Tesla Gun | `tcp_opts: [send_timeout: ms]` on direct Gun 2 TCP connections | Socket default when omitted by Tesla | Tesla passes `tcp_opts: []` by default, overriding Gun's fallback TCP list with 15,000 and close on timeout. TLS options are a separate path |
| Tesla Httpc | `socket_opts: [send_timeout: ms]` | Socket default | Socket configuration. OTP does not support persistent connections with per-request `socket_opts` |
| Tesla Ibrowse | `socket_options: [send_timeout: ms]` | Socket default | Forwarded socket setting. The worker's request timer is separate |
| Tesla Hackney | `connect_options: [send_timeout: ms]` | Transport dependent | Socket option on supported TCP paths. The top-level HTTP/2 control covers flow control separately |
| Hackney 4.15 | `send_timeout: ms` | 30,000 | HTTP/2 DATA blocked on flow control. Supports `:nonblock` and ∞. No equivalent top-level option in 1.23 |
| Mint family | `proxy: {scheme, host, port, [tunnel_timeout: ms]}` | 30,000 | HTTP CONNECT or SOCKS tunnel replies. For Tesla Mint set adapter `:proxy`, for Finch pool `conn_opts: [proxy: ...]`, for Req `connect_options: [proxy: ...]`. Separate from proxy socket connect |
| Hackney 4.15 | `:recv_timeout` for HTTP CONNECT | ∞ fallback for that proxy read | Can expire during proxy negotiation. SOCKS5 uses the connect setting for negotiation, with a separate TLS step |
| Gun 2.9 | `:domain_lookup_timeout` and `:tls_handshake_timeout` | ∞ each in Gun | No direct Tesla adapter pass-through for these top-level keys. A preconfigured connection has its own setup history |
| Gun 2.9 | `:gun.await_up/1` and proxy `:gun.await/2` | 5,000 each | Tesla invokes the default waits in its normal setup and HTTP CONNECT paths. Changing adapter `:timeout` does not change those calls |
| Gun 2.9 | `socks_opts: %{tls_handshake_timeout: ms}` | ∞ | Tunnel-specific TLS step on the SOCKS path, separate from direct TLS |
| Gun 2.9 | `http2_opts: %{preface_timeout: ms, settings_timeout: ms}` | 5,000 each | Cowlib 2.24 HTTP/2 preface and SETTINGS acknowledgment. Neither limits the response body |

### Connection lifetime, reuse and retries

These settings govern reuse and retries. Defaults come from source inspection.
See the [retry experiment](#retry-boundaries) for observed middleware behavior.

| Client | Configuration | Default in ms unless noted | Purpose |
| --- | --- | --- | --- |
| Tesla Finch or Req | Pool `:conn_max_idle_time` | ∞ | HTTP/1 connection reuse, checked at checkout |
| Tesla Finch or Req | Pool `:pool_max_idle_time` | ∞ | HTTP/1 idle pool termination. In Req use `finch: [pool_max_idle_time: ms]` instead of the deprecated top-level option |
| Tesla Finch or Req | Pool `http2: [ping_interval: ms]` | ∞ | Send an HTTP/2 ping after inactivity |
| Tesla Finch or Req | Pool `http2: [max_connection_age: ms, max_connection_age_jitter: ms]` | ∞ and 0 | Drain and replace an HTTP/2 connection. In-flight streams may finish |
| Httpc | Profile `:keep_alive_timeout` | 120,000 | Idle keep-alive connection lifetime, set via `:httpc.set_options/2` on the selected profile |
| Httpc | Profile `:pipeline_timeout` | 0 | Zero disables pipelining. Positive values bound the idle pipeline, separate from the request timer |
| Httpc | OTP HTTP option `:autoretry` | ∞ | Maximum accepted Retry-After delay on a native retry. Zero disables it. Tesla omits this key from its HTTP option list, so it cannot be configured through the adapter as an HTTP option |
| Ibrowse | Application or config `:inactivity_timeout` | 10,000 fallback | Unused connection expiry. Active requests read the request's own option, default ∞ |
| Hackney 1.23 | Pool `:timeout` | 150,000 | Lifetime of an unused checked-in socket |
| Hackney 4.15 | Pool `:keepalive_timeout` or `:timeout`, app `:max_keepalive_timeout` | 2,000 effective default cap | The pool applies the smaller of configured idle time and the cap. Top-level `timeout: ms` does not create a request deadline |
| Gun 2.9 | `http_opts` or `http2_opts` map with `:keepalive`, `:closing_timeout` | ∞ and 15,000 | Idle keepalive interval and graceful close limit. HTTP/2 `:keepalive_tolerance` counts unacknowledged pings |
| Gun 1.3.3 | `:connect_timeout`, `:retry_timeout`, protocol `:keepalive` | ∞, 5,000, 5,000 | Legacy Gun passes connect timeout to the selected transport. Gun 2 times TCP and TLS separately. The Tesla response wait remains separate |
| Req | `:retry`, `:max_retries`, `:retry_delay` | Safe transient retries, up to 3 retries | GET and HEAD may retry a transport timeout. The tested HTTP/2 `Req.HTTPError` with `:timeout` is outside the default HTTP/2 retry list. Set `retry: false` to measure one attempt |
| Tesla Retry | `:delay`, `:max_delay`, `:max_retries`, `:use_retry_after_header` | 50, 5,000, 5 retries, false | Optional middleware. `[Timeout, Retry]` shares a deadline across attempts and sleeps. `[Retry, Timeout]` grants a new wait per attempt |
| Tesla SSE | Reconnect `:delay` and `:max_delay` | 3,000 and 60,000 | Reconnect delay and server retry cap. `:timeout` and `:recv_chunk_timeout` on a stream read are surfaced to the consumer |

Finch 0.25 also has an internal HTTP/2 safeguard for a stalled pool process. The
synchronous waiting loop raises after twice the configured integer request
timeout, with a 2,000 ms minimum. If the request timeout is unbounded, the
calculation uses the integer receive timeout instead. This is separate from the
stream timers and has no public option.

For `:infinity`, check the individual option. For example, the Mint proxy tunnel
implementation adds a numeric duration to a monotonic timestamp. Disabling one
timer does not disable the others.

## Measured behavior

Local HTTP/1.1 and HTTP/2 fixtures checked the entire body on successful
requests. The prompt response had no delay. The header case delayed the first
response by 360 ms. The steady case sent six pieces 60 ms apart. The stalled
case paused 360 ms after the first piece. Unless stated otherwise, each run reduced
one native setting from 1,000 to 160 ms. The Tesla middleware comparison used
default adapter settings. Req retries were disabled outside the retry
experiment. Times are observations. Allow for scheduling differences in tests.

### Direct Hackney requests

The original failure is reproducible without a pool. A local HTTP/1.1 peer
delayed its response for 6,000 ms. Each request used Hackney 4.15.0 with
`pool: false` and the same Tesla middleware timeout of 10,000 ms.

| Middleware timeout | Hackney receive setting | Result |
| --- | --- | --- |
| 10,000 | Omitted | `{:error, :timeout}` at 5,019 ms |
| 10,000 | `recv_timeout: 10_000` | HTTP 200 in 6,045 ms |

The [existing test](../test/tesla/adapter/hackney_test.exs#L60-L68) exercises
an explicit 100 ms receive limit. To check the interaction with middleware,
use a direct connection and compare the settings above against the same
delayed response. Check pooled connections separately because the selected
connection can carry settings from earlier requests.

### HTTP/1.1 buffered GET

The prompt response and the 1,000 ms controls succeeded. Times show a
representative run. Reversing the order on the locked versions reproduced the
classifications. Error atoms omit the surrounding `{:error, reason}` tuple.

| Client | Timer at 160 ms | Delayed headers | Steady data | Stalled body | Observed error |
| --- | --- | --- | --- | --- | --- |
| All Tesla adapters | Middleware `:timeout` | Expired 160–161 | Expired 160 | Expired 160–161 | `:timeout` |
| Httpc | `:timeout` | Expired 161 | Expired 160 | Expired 160 | `:timeout` |
| Ibrowse | `:timeout` | Expired 160 | Expired 160 | Expired 160 | `:req_timedout` |
| Ibrowse | `:inactivity_timeout` | Expired 161 | OK 365 | Expired 160 | `:req_timedout` |
| Hackney 1.23 | `:recv_timeout`, pooled and direct | Expired 161 | OK 365 | Expired 160 | `:timeout` |
| Hackney 4.15 | `:recv_timeout`, pooled and direct | Expired 160 | OK 366 | Expired 160 | `:timeout` |
| Gun | `:timeout` | Expired 160 | OK 366 | Expired 160 | `:recv_response_timeout` or `:recv_body_timeout` |
| Mint | `:timeout` | Expired 161 | OK 365 | Expired 160 | `:timeout` |
| Tesla Finch | `:receive_timeout` | Expired 161 | OK 365 | Expired 160 | `:timeout` |
| Tesla Finch | `:request_timeout` | Late 362 | Expired 183 | Late 361 | `:timeout` |
| Req | `:receive_timeout` | Expired 160 | OK 365 | Expired 160 | `Req.TransportError` with `:timeout` |
| Req | `:request_timeout` | Late 361 | Expired 182 | Late 360 | `Req.TransportError` with `:timeout` |

Finch HTTP/1 starts its response budget after upload. It calls `Mint.HTTP.recv`
with the full receive timeout and subtracts elapsed read time afterward. It does
not interrupt the blocked read at the request timeout. Time spent in user
callbacks is outside that subtraction. With a 160 ms budget, the third 60 ms
piece triggers detection near 180 ms. A silent peer can keep the call blocked
much longer.

### Incomplete HTTP/1.1 headers

The server sent the status line and the beginning of one header field
immediately. In the slow case it then sent one character every 60 ms, six times.
Only then did it terminate the header block and send the body. The stalled
control paused for 360 ms before sending the field value. All 1,000 ms controls
passed. Both runs at 160 ms agreed.

| Client | Timer at 160 ms | Silent pause | One byte every 60 ms | What advances the clock |
| --- | --- | --- | --- | --- |
| Httpc | `:timeout` | Expired | Expired 160 | Total request wait continues across partial input |
| Ibrowse | `:inactivity_timeout` | Expired | OK 366 | Connection activity |
| Hackney 4.15, direct and pooled | `:recv_timeout` | Expired | OK 365–366 | Bytes received |
| Gun | `:timeout` | Expired | Expired 160–161 | Waits for the response message with headers. Fragment bytes do not satisfy that wait |
| Mint | `:timeout` | Expired | OK 365–366 | Packet read |
| Tesla Finch | `:receive_timeout` | Expired | OK 365 | Socket read |
| Req | `:receive_timeout` | Expired | OK 366 | Socket read through Finch |

Gun uses the same setting again for body messages. It cannot independently cap
only the first header block. This test explains why passing the steady-body test
alone is insufficient to classify two timers as equivalent.

### HTTP/2 and the Finch version boundary

The Finch, Req, Mint and Gun probes used cleartext HTTP/2. The Hackney probe
used TLS with a temporary certificate verified by the client. Each server
checked the protocol. Pooled Hackney requests reused one connection with stream
IDs 1 through 17. Each row below isolates a 160 ms timer. The matching controls
use 1,000 ms. On the dedicated HTTP/2 pool, Finch 0.25 sets the timers after
starting the stream, then rearms only the idle timer on status, headers or data
for that stream.

| Client and version | Timer | Delayed headers | Steady data | Stalled body | Meaning |
| --- | --- | --- | --- | --- | --- |
| Tesla and Req on Finch 0.25 | `:receive_timeout` | Expired | OK 365 | Expired | Resets on response progress |
| Tesla and Req on Finch 0.25 | `:request_timeout` | Expired | Expired 160 | Expired | One response budget per dispatched stream |
| Tesla and Req on Finch 0.24 | `:receive_timeout` | Expired | Expired 160 | Expired | One timer for the stream, even with regular progress |
| Tesla and Req on Finch 0.24 | `:request_timeout` | OK | OK 365–366 | OK | No independent HTTP/2 timer for this option |
| Tesla Mint | `:timeout` | Expired | OK 366 | Expired | Packet waits are connection-wide |
| Tesla Gun | `:timeout` | Expired | OK 366 | Expired | Per matching response or data message |
| Tesla Hackney 4.15, TLS, direct and pooled | `:recv_timeout` | Expired | OK 365–368 | Expired | Synchronous stream timer resets on response progress in sequential tests |

For Finch 0.25, Tesla buffered errors contained
`%Finch.Error{reason: :timeout}`. Req returned
`%Req.HTTPError{protocol: :http2, reason: :timeout}`. Neither identifies which
timer fired. A streamed Tesla Finch response can raise `Tesla.Error` during
consumption instead.

Finch introduced `:request_timeout` in 0.17. Its HTTP/2 behavior changed in
0.25. Source checks of
[0.21](https://github.com/sneako/finch/blob/v0.21.0/lib/finch/http2/pool.ex) and
0.22 show the same HTTP/2 one-shot receive timer as 0.24. The
[Tesla Finch documentation](../lib/tesla/adapter/finch.ex#L84-L88)
still describes HTTP/1-only support at the revision examined.

### Concurrent Hackney HTTP/2 streams

**A second request can change the first request's timeout.** The server held
stream A until stream B completed on the same TLS connection. A then received
its headers and first body part, followed by a 360 ms pause. The server verified
a shared connection PID and different stream IDs. The expected result uses
only A's configured receive timeout.

| A receive limit | B setting | Expected A | Observed A |
| --- | --- | --- | --- |
| 1,000 | `recv_timeout: 1_000` | Complete | Complete |
| 160 | `recv_timeout: 160` | Expire | Expired |
| 1,000 | `recv_timeout: 160` | Complete | Expired |
| 160 | `recv_timeout: 1_000` | Expire | Complete |
| 160 | `recv_timeout: :infinity` | Expire | Complete |
| 160 | Omitted, no middleware | Expire | Expired |
| 160 | Omitted, middleware 1,000 | Expire | Expired |

Hackney 4.15 stores the most recent receive limit on the connection. It keeps
a separate timer reference for each stream, but reads the shared value again
when restarting a timer after progress. This explains why A can inherit B's
shorter or longer wait after B has already finished.

The two controls where B omits `:recv_timeout` agree. With only the middleware
on B, A still expired as configured. Explicitly setting `:infinity` on B
allowed A to finish despite its 160 ms limit. Preserving this distinction
matters when evaluating changes to adapter defaults.

### Waiting for a pool

The HTTP/1 server held a first request for 360 ms. Finch had one connection and
one pool shard. Hackney used one host slot. The second request never reached the
server with a 160 ms wait. All long controls reached it and returned 200. The
HTTP/2 fixture delayed server SETTINGS during creation of a fresh pool with
`wait_for_server_settings?: true`.

| Client | Setting | 160 ms | 1,000 ms | Failure form |
| --- | --- | --- | --- | --- |
| Tesla Finch HTTP/1 | `pool_timeout` | 160–162 | OK 362–365 | Raised `RuntimeError` on checkout |
| Req HTTP/1 | `finch: [pool_timeout: ms]` | 160 | OK 362–363 | Raised `RuntimeError` even with `Req.get` |
| Tesla Hackney 4.15 | `checkout_timeout` | 160–165 | OK 375–385 | Returned `{:error, :checkout_timeout}` |
| Tesla Finch HTTP/2 | `pool_timeout` | 160 | OK 362 | Returned `Finch.Error` with `:pool_not_available` |
| Req HTTP/2 | `finch: [pool_timeout: ms]` | 160 | OK 361 | Returned `Req.HTTPError` with `:pool_not_available` |

Reducing only `:request_timeout` or `:receive_timeout` to 160 ms still allowed
the 360 ms HTTP/2 pool startup. On a ready pool, a short pool timeout did not
interrupt the slow response.

### Finch streaming during checkout

With Finch 0.25.0, one busy HTTP/1 connection and `pool_timeout: 1_000`, the
server released the connection 360 ms after the second request entered the
queue. The second response was immediate. The results held in both test orders.

| Tesla Finch response | `:receive_timeout` | Reached server | Result |
| --- | --- | --- | --- |
| Buffered | 160 | Yes | HTTP 200 in 361–366 ms |
| Buffered | 1,000 | Yes | HTTP 200 in 360–361 ms |
| `response: :stream` | 160 | No | `{:error, :timeout}` at 160 ms |
| `response: :stream` | 1,000 | Yes | HTTP 200 in 361 ms |

All immediate-release controls returned the expected body. The short streamed
request emitted a Finch queue start event without a checkout completion.
The server saw no second request even after another 1,000 ms. Tesla starts
[waiting for headers](../lib/tesla/adapter/finch.ex#L182-L220) as soon as it
launches the streaming task. The task may still be waiting for a connection.

### Connection setup and TLS

The server accepted TCP on a new loopback port, read the TLS ClientHello, then
stayed silent for 360 ms before closing. Times are measured from ClientHello.
The 1,000 ms control therefore ends in a closed connection. These tests identify
timers that reach the TLS handshake. They do not measure DNS, TCP packet loss or
certificate validation.

| Client | Setting under test | 160 ms | 1,000 ms | What the caller saw at 160 ms |
| --- | --- | --- | --- | --- |
| Tesla Httpc | `connect_timeout` | 163 | 364 | `:econnrefused` in both cases because the adapter collapses failed connects |
| Tesla Ibrowse | `connect_timeout` | 158 | 369 | `:timeout` with a CA file. Without one, OTP rejected the TLS options before ClientHello |
| Tesla Hackney 4.15 direct | `connect_timeout` | 161 | 361 | `:connect_timeout` |
| Tesla Hackney 4.15 pooled | `connect_timeout` | 161 | 363 | `:timeout` |
| Tesla Gun 2.9 | `connect_timeout` | 362 | 362 | `{:down, {:shutdown, :closed}}` in both cases. Its TCP timer did not cover TLS |
| Tesla Mint | `transport_opts: [timeout: ms]` | 161 | 361 | `Mint.TransportError` with `:timeout` |
| Tesla Finch HTTP/1 | Pool `conn_opts: [transport_opts: [timeout: ms]]` | 161 | 364 | `:timeout` |
| Req HTTP/1 | `connect_options: [timeout: ms]` | 161 | 362 | `Req.TransportError` with `:timeout` |

### Native defaults under a longer deadline

All 500 ms header delay controls succeeded. The delayed response waited 2,500 ms
for headers. Every Tesla client used
`{Tesla.Middleware.Timeout, timeout: 4_000}`. Req used its default pool and
`retry: false`.

| Client | Adapter defaults | Explicit native read wait of 4,000 ms |
| --- | --- | --- |
| Tesla Httpc | OK 2,500 | Not needed |
| Tesla Ibrowse | OK 2,500 | Not needed |
| Tesla Hackney 4.15 direct and pooled | OK 2,501 | Not needed |
| Tesla Gun | `:recv_response_timeout` at 1,001 | OK 2,500 with adapter `timeout: 4_000` |
| Tesla Mint | `:timeout` at 2,000 | OK 2,500 with adapter `timeout: 4_000` |
| Tesla Finch | OK 2,501 | Not needed |
| Req | OK 2,501 | Not needed |

### Retry boundaries

A server returned 503 after 100 ms, then 200 after another 100 ms. Both clients
used the same named HTTP/1 Finch pool, one retry and a 1 ms delay. Tesla retried
503 via `:should_retry`. Req used its default safe retry policy with the retry
count and delay overridden. The server observed two GETs in every measured
trial, including the timed-out trial.

| Client and middleware order | 160 ms | 1,000 ms | Scope |
| --- | --- | --- | --- |
| Tesla `[Timeout, Retry]` | Expired 160 | OK 203–204 | One caller budget, including the sleep |
| Tesla `[Retry, Timeout]` | OK 204 | OK 203–204 | New caller budget per attempt |
| Req `:request_timeout` | OK 203–204 | OK 203 | New Finch response budget per attempt |

### Redirect boundaries

The same-origin HTTP/1.1 server waited 100 ms for each response. It returned a
302 and then a 200 with a verified body. With retries disabled, the server saw
one GET on each path in every run, including when the caller timed out.

| Client and middleware order | 160 ms | 1,000 ms | Scope |
| --- | --- | --- | --- |
| Tesla `[Timeout, FollowRedirects]` | Expired 160 | OK 202 | One caller budget across hops |
| Tesla `[FollowRedirects, Timeout]` | OK 201–202 | OK 202–203 | New caller budget per hop |
| Req `:request_timeout` | OK 201–202 | OK 201–205 | New Finch response budget per hop |

[FollowRedirects](../lib/tesla/middleware/follow_redirects.ex#L79-L104) reruns
the rest of the stack.
[Req's redirect step](https://github.com/wojtekmach/req/blob/v0.7.5/lib/req/steps.ex#L1467-L1496)
runs the redirected request again. A caller timing out does not prove the
server stopped processing work it already received.

### Streams after the middleware returns

Each HTTP/1.1 server sent 200 headers immediately and the body 360 ms later.
Each plain 1,000 ms read verified the entire body. In the wrapped column the
caller got HTTP 200 in at most 1 ms. The reported outcome is what happened when
it then enumerated the body.

| Tesla adapter and mode | Plain 160 ms read | Middleware 160 ms and adapter read 1,000 ms | Implication |
| --- | --- | --- | --- |
| Gun `body_as: :stream` | `Tesla.Error` with `:recv_chunk_timeout` | Complete body after 361 ms | The middleware had already returned. Gun routed stream messages to the caller |
| Mint `body_as: :stream` | `Tesla.Error` with `:timeout` | Immediate `Tesla.Error` with `Mint.TransportError` reason `:closed` | A delayed body was no longer readable after task exit |
| Finch `response: :stream` | `Tesla.Error` with `:timeout` | `ArgumentError` about task ownership after 1,008 ms | The consumer could not manage the task created in the timeout process |

These results cover delayed, separately delivered bodies. A body already
buffered with the headers can hide an ownership problem. For these Mint and
Finch paths, avoid wrapping lazy consumption in the current timeout task until
that handoff is fixed. Use native read limits when streaming. A caller deadline
for an entire stream would have to remain active through consumption.

Req's `into: :self` returns a process-bound asynchronous body. Consume it in the
process that initiated the request. A callback or collectable instead runs
during the request. Hackney `async: true` returns a native handle after status
and headers, with no separate `after` clause in Tesla's header receive loop.
Httpc and Ibrowse have no equivalent lazy response-body mode implemented by
these Tesla adapters. These last observations are source checks.

## Verification

With the test dependencies installed, run the existing suites from the
repository root. These cover adapter behavior and the middleware in isolation
as well as the combined cases linked in [Code paths](#code-paths).

```sh
mix test test/tesla/middleware/timeout_test.exs \
  test/tesla/middleware/retry_test.exs \
  test/tesla/middleware/follow_redirects_test.exs \
  test/tesla/adapter
```

The measurement tables also include separate loopback experiments. A green
test run alone does not cover the open cases. To extend a table, record the
Tesla revision, dependency versions, protocol, pool settings, middleware order
and whether the body was buffered or consumed later.

1. Start with a prompt response and verify the status and complete body.
1. Hold other timers at 1,000 ms. Compare the timer under test at 1,000 and
   160 ms against the same 360 ms delay. Reverse the order to check for state
   left on a reused connection.
1. Record monotonic elapsed time and the peer's observations. For HTTP/2,
   record the connection identity and stream IDs. For streams, time the
   initial call and enumeration independently.
1. Record the exact error, exception or exit, including which phase failed.
   Link a test or versioned source and update the work queue. Keep source-only
   claims separate from runtime measurements.

The [TLS helper](../test/support/tls.ex) and
[Mint HTTP/2 fixtures](../test/tesla/adapter/mint_test.exs#L448-L480)
provide starting points for local peer tests.

## Dependency sources

| Area | Implementation and version |
| --- | --- |
| Req 0.7.5 | [Option precedence and pool setup](https://github.com/wojtekmach/req/blob/v0.7.5/lib/req/finch.ex#L545-L680), [dispatch](https://github.com/wojtekmach/req/blob/v0.7.5/lib/req/finch.ex#L235-L241), [retries](https://github.com/wojtekmach/req/blob/v0.7.5/lib/req/steps.ex#L1738-L1840), [stream owner](https://github.com/wojtekmach/req/blob/v0.7.5/lib/req/response_async.ex#L48-L78) |
| Finch 0.25 | [Pool defaults](https://github.com/sneako/finch/blob/v0.25.0/lib/finch.ex#L550-L599), [checkout](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http1/pool.ex#L48-L93), [HTTP/1 reads](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http1/conn.ex#L280-L342), [HTTP/2 timers](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http2/pool.ex#L736-L835), [safeguard](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http2/pool.ex#L904-L913) |
| Finch version change | [Release notes](https://github.com/sneako/finch/blob/v0.25.0/CHANGELOG.md#L3-L15), [0.24 HTTP/2](https://github.com/sneako/finch/blob/v0.24.0/lib/finch/http2/pool.ex#L765-L773), [0.22 HTTP/2](https://github.com/sneako/finch/blob/47c4e1060af5ebe05544ec897e2863674357e3e1/lib/finch/http2/pool.ex#L735) |
| Mint 1.12.1 | [Transport options](https://github.com/elixir-mint/mint/blob/v1.12.1/lib/mint/http.ex#L385-L414), [proxy tunnel](https://github.com/elixir-mint/mint/blob/v1.12.1/lib/mint/tunnel_proxy.ex#L22-L65) |
| Gun | [2.9 TCP, DNS and TLS](https://github.com/ninenines/gun/blob/2.9.0/src/gun.erl#L1255-L1366), [connection readiness](https://github.com/ninenines/gun/blob/2.9.0/src/gun.erl#L1025-L1055), [1.3.3 transport](https://github.com/ninenines/gun/blob/1.3.3/src/gun.erl#L675-L689) |
| Hackney 4.15 | [Direct setup](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney.erl#L145-L171), [pool defaults](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_pool.erl#L1170-L1186), [read waits](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L3412-L3443), [shared receive setting](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L1358-L1367), [HTTP/2 timer reset](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L3978-L4007), [HTTP/2 sends](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L4212-L4241) |
| Hackney 1.23 | [Receive timeout](https://github.com/benoitc/hackney/blob/1.23.0/src/hackney_connect.erl#L64-L85), [pool checkout](https://github.com/benoitc/hackney/blob/1.23.0/src/hackney_pool.erl#L73-L116) |
| OTP 28.5 | [Httpc options](https://github.com/erlang/otp/blob/OTP-28.5/lib/inets/src/http_client/httpc.erl#L265-L282), [synchronous wait](https://github.com/erlang/otp/blob/OTP-28.5/lib/inets/src/http_client/httpc.erl#L1287-L1309), [handler timer](https://github.com/erlang/otp/blob/OTP-28.5/lib/inets/src/http_client/httpc_handler.erl#L1241-L1259) |
| Ibrowse 4.5.0 | [Request and connect options](https://github.com/cmullaparthi/ibrowse/blob/v4.5.0/src/ibrowse.erl#L215-L243), [active and idle timers](https://github.com/cmullaparthi/ibrowse/blob/v4.5.0/src/ibrowse_http_client.erl#L2195-L2219) |
