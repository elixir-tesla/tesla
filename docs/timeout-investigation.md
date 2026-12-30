# HTTP timeout investigation

Background on <https://github.com/elixir-tesla/tesla/issues/151>.

Which timeout guarantees can callers rely on when they switch HTTP adapters?

For buffered requests, `{Tesla.Middleware.Timeout, timeout: ms}` limits how long
the caller waits for downstream work. A shorter native timer can still end the
request first. No native option in the comparison has the same scope across all
adapters and Req.

**When moving from HTTPoison**, map `:timeout` to Hackney's
`:connect_timeout`. Set `:recv_timeout` separately. On Req, the closest
HTTP/1 equivalents are `connect_options: [timeout: ms]` and
`receive_timeout: ms`. For a separate pool wait, use the
[Req example with `:finch` and `:conn_opts`](#req-and-finch-precedence).
The [HTTPoison measurements](#httpoison) show where these mappings diverge.

**For a slow direct Hackney request**, use an explicit `:recv_timeout`
alongside the [caller deadline](#direct-hackney-requests). Avoid writing a
default receive limit on a shared connection. In Hackney 4.15 the last
explicit setting can change [another HTTP/2 stream's
timer](#concurrent-hackney-http2-streams).

[Work queue](#work-queue) · [Code paths](#code-paths) ·
[Support matrix](#support-matrix) · [Configuration](#configuration-reference) ·
[Measurements](#measured-behavior) · [HTTPoison](#httpoison) ·
[Other clients](#other-http-clients) · [Wrappers](#wrappers-and-sdks) ·
[Local results](#local-regression-results) ·
[Verification](#verification) ·
[Dependency sources](#dependency-sources)

## Work queue

A check marks a completed investigation or test. The [matrix](#support-matrix)
describes the [baseline](#code-paths). The [local regression results](#local-regression-results)
cover changes tested separately. Those changes have not shipped.

### Hackney and the caller deadline

- [x] Reproduce the 5,000 ms receive limit under a 10,000 ms deadline on
  Hackney 1.23 and 4.15.
- [x] Compare omitted and explicit receive limits on a
  [direct connection](#direct-hackney-requests).
- [x] Check [concurrent HTTP/2 streams](#concurrent-hackney-http2-streams)
  with explicit limits, default options and middleware.
- [x] Test direct requests, client and request overrides, and a later
  request on the same named pool. See [Hackney receive limits](#hackney-receive-limits).
- [x] Test both stream arrival orders with a shared connection, distinct
  stream IDs, a 160 ms receive limit and a 360 ms stall.
- [x] Compare implicit receive settings against the [mixed explicit
  control](#hackney-receive-limits). Leave shared settings unchanged.

### Adapter behavior

- [x] Compare [incomplete headers](#incomplete-http11-headers), steady and
  stalled bodies, pool contention and TLS.
- [x] Verify both peer requests across [retries](#retry-boundaries) and
  [redirects](#redirect-boundaries) with both middleware orders.
- [x] Verify [delayed Mint and Finch bodies](#stream-ownership-and-cleanup),
  early halt, resource cleanup and Gun's explicit `:reply_to`.
- [x] Document the [Finch HTTP/2 version change](#http2-and-the-finch-version-boundary)
  and test the [streaming header wait during checkout](#finch-streaming-during-checkout).
- [x] Check [Gun and Mint defaults](#native-defaults-under-a-longer-deadline)
  and decide whether to extend them implicitly.
- [x] Check error matches and distinguish [downstream timeout exits](#identifying-the-expired-timer)
  without changing the default return value.

### Experiments

- [x] Isolate [DNS and TCP](#dns-and-tcp), [HTTP CONNECT and TLS](#proxy-and-tls-budgets)
  and test consecutive delays.
- [x] Compare [blocked sends and upload flow control](#blocked-writes-and-upload-windows),
  including body byte counts and early server responses.
- [x] Separate [consumer delays from peer delays](#slow-consumers-and-slow-peers)
  and identify the process waiting for each read.
- [x] Measure [socket and pool eviction, keepalive and connection age](#connection-lifetime-under-load)
  under load. The measurements cover HTTP/1.1 and HTTP/2. HTTP/3 was not tested.

### Ecosystem comparisons

- [x] Trace [HTTPoison options](#httpoison) across releases. Test checkout,
  DNS, TCP, TLS, connection reuse and responses over HTTP/1.1 and HTTP/2.
- [x] Compare [other HTTP clients](#other-http-clients) under the same
  stalls and steady traffic. Check complete bodies, late work and redirects.
- [x] Verify [OAuth2 and ExAws](#wrappers-and-sdks) against different
  backends and trace timeout options through other callers.

## Code paths

The code references use Tesla [`ef9091d`](https://github.com/elixir-tesla/tesla/commit/ef9091d323f8681a7f220b33198964a7f9239c1b)
(project version 1.23.0). Measurements were taken on 2026-12-27 with
Elixir 1.19.6 and OTP 28.5 with inets 9.6.2 unless noted.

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
| Hackney | [`request/2`](../lib/tesla/adapter/hackney.ex#L102-L110) merges adapter options. [`request/5`](../lib/tesla/adapter/hackney.ex#L125-L127) passes them to Hackney. An omitted `:recv_timeout` leaves the receive limit to Hackney. | [Default and explicit receive timeouts](../test/tesla/adapter/hackney_test.exs#L60-L100) |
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

The caller can still time out after Hackney has returned a complete HTTP
response. For example, a decoder inside the timeout middleware can spend
the remaining time processing the body. Before retrying a write, account
for the possibility that the server already processed it.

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

**Compatibility decision.** Keep `{:error, :timeout}`. Existing
[timeout tests](../test/tesla/middleware/timeout_test.exs#L92-L125) match that
tuple. [Retry](../lib/tesla/middleware/retry.ex#L89-L120) passes the result to
the caller's retry predicate. [SSE](../lib/tesla/middleware/sse.ex#L397-L402)
also distinguishes read timeout reasons from disconnects. Re-raising the
downstream exit could terminate a caller that currently handles an error.

When the exit's origin matters, put a handler immediately inside the timeout.
This example tags the exit before the task returns.

```elixir
tag_exit = fn env, next ->
  try do
    Tesla.run(env, next)
  catch
    :exit, {:timeout, context} -> {:error, {:downstream_timeout, context}}
  end
end

client =
  Tesla.client([{Tesla.Middleware.Timeout, timeout: 100}, tag_exit], fn _ ->
    exit({:timeout, :child_call})
  end)

{:error, {:downstream_timeout, :child_call}} = Tesla.get(client, "http://example.test/")
```

In the controls, a 300 ms sleep and a direct return of `{:error, :timeout}`
both yielded `{:error, :timeout}`. The handler distinguishes an exit only.
Identifying a returned adapter error requires recording it inside the stack.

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
[timeout definitions](#timeout-definitions). For other BEAM clients, see
[HTTPoison](#httpoison) and the [extended comparison](#other-http-clients).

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
| HTTPoison 2.3.0 on Hackney 1.23 | No | Exact `hackney: [checkout_timeout: ms]` | Partial `:timeout` | No | Partial `:recv_timeout` per read | No |
| HTTPoison 3.0.1 on Hackney 4.15, HTTP/1 | No | Partial `hackney: [checkout_timeout: ms]` | Partial `:timeout` | No | Partial `:recv_timeout` per read, retained on reuse | No |
| HTTPoison 3.0.1 on Hackney 4.15, HTTP/2 | No | Partial shared capacity | Partial `:timeout` | No | Partial `:recv_timeout` on buffered streams | No |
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

A successful socket write only confirms local acceptance. Socket options
depend on the transport and OTP. Compare the [upload tests](#blocked-writes-and-upload-windows)
and [proxy setup tests](#proxy-and-tls-budgets) with the source defaults below.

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
See [connection lifetime under load](#connection-lifetime-under-load) and
[retry boundaries](#retry-boundaries) for runtime checks.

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

Hackney sets the five-second receive limit for direct connections. The Tesla
adapter forwards an explicit `:recv_timeout` and otherwise leaves Hackney's
default in place. The middleware enforces a separate deadline for the caller.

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

### DNS and TCP

These HTTP/1.1 probes used the connect settings from the TLS table, new
loopback ports and a fresh hostname per lookup. Each prompt control returned
HTTP 200. We reversed the timer order and recorded both the client's elapsed
time and whether the server saw a GET.

- **DNS only.** A local UDP resolver held the A response for 360 ms. AAAA
  queries received an immediate empty answer. The 1,000 ms controls returned
  HTTP 200 in 361–370 ms. The resolver received the A query even when the
  client reported `:nxdomain`.
- **TCP only.** In an isolated Linux network namespace, fill a listener with
  backlog 1 using two completed connections. Release them after 360 ms.
  The next handshake had to wait for a TCP retransmission. The 2,400 ms
  controls returned HTTP 200 in 1,023–1,058 ms. Delaying `accept` on an
  empty queue would let the handshake finish immediately.
- **DNS then TCP.** Delay the A answer 360 ms and release the full backlog
  720 ms after starting the request. Each stage alone fit within 1,200 ms.
  Together they took 1,384–1,424 ms with a 2,400 ms limit. The Linux runs
  used Elixir 1.18.6, OTP 28 and inets 9.6.2.5 with the same client versions.

| Client | DNS only, 160 ms | TCP only, 160 ms | DNS then TCP, 1,200 ms |
| --- | --- | --- | --- |
| Tesla Httpc | `:econnrefused` at 161 | `:econnrefused` at 161 | Expired 1,201–1,205 |
| Tesla Ibrowse | `:nxdomain` at 162 | `:timeout` at 161 | Expired 1,201–1,204 |
| Tesla Hackney 4.15, direct and pooled | `:connect_timeout` at 262 | `:connect_timeout` at 161 | Expired 1,302 |
| Tesla Gun 2.9 | OK 362–363 | `{:down, {:shutdown, :timeout}}` at 161 | OK 1,401–1,406 |
| Tesla Mint | `:nxdomain` at 161 | `:timeout` at 161 | Expired 1,201 |
| Tesla Finch | `:nxdomain` at 162–163 | `:timeout` at 163 | Expired 1,201–1,204 |
| Req | `:nxdomain` at 162–168 | `:timeout` at 162–168 | Expired 1,202–1,206 |

Only Gun reached the server with the short DNS and combined limits. Its
`:connect_timeout` starts after lookup. The other clients did not complete
the combined delay with 1,200 ms. Hackney exceeded that limit by about
100 ms when resolving a name. A reported error does not identify the exact
phase or guarantee a hard return time.

### Proxy and TLS budgets

A loopback HTTP proxy read CONNECT and delayed its 200 response. It then
waited for ClientHello before delaying a peer-verified TLS handshake. The
client used HTTP/1.1 through the tunnel. Set `:tunnel_timeout` in the proxy
tuple and `transport_opts: [timeout: ms]` on the destination. Each column
uses the same value for both limits. Times include setup.

| Client | CONNECT delayed 360, limits 160 | TLS delayed 360, limits 160 | Both delayed 100 each, limits 160 |
| --- | --- | --- | --- |
| Tesla Mint | Tunnel timeout 161–162 | Timeout 161–162 | OK 206–252 |
| Tesla Finch | Tunnel timeout 161–211 | Timeout 162–213 | OK 208–209 |
| Req | Tunnel timeout 161 | Timeout 161–167 | OK 216–217 |

The proxy observed no ClientHello on a tunnel timeout and no GET on a TLS
timeout. All single-delay controls with 1,000 ms limits returned 200. Both
100 ms delays succeeded together because the tunnel wait and TLS upgrade
each got a fresh budget. Adding a 160 ms Tesla caller deadline to the Mint
case ended it 160–161 ms after starting the request. The proxy had seen
ClientHello but no GET.

### Connection setup and TLS

The server accepted TCP on a new loopback port, read the TLS ClientHello, then
stayed silent for 360 ms before closing. Times are measured from ClientHello.
The 1,000 ms control therefore ends in a closed connection. These tests
isolate the TLS handshake from the
[DNS and TCP trials](#dns-and-tcp). The [proxy trials](#proxy-and-tls-budgets)
also checked successful certificate verification.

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

### Blocked writes and upload windows

The same upload can stop because the OS cannot accept another write or
because HTTP/2 does not permit another DATA frame. Test the two conditions
separately. Byte counts below are body bytes the peer actually read. They
vary with buffering.

- **HTTP/1.1.** Stream 8,388,608 bytes in 16,384-byte chunks with a known
  length. Request 16,384-byte client send and server receive buffers, enable
  `:send_timeout_close` and stop reading for 360 ms after headers.
- **HTTP/2.** Send 131,072 bytes. After 65,535 bytes, withhold both connection
  and stream WINDOW_UPDATE frames for 360 ms. Mint used a cleartext connection
  and a streamed body. Hackney 4.15 used a direct TLS connection with peer
  verification, negotiated HTTP/2 and a binary body.

For Mint, use `transport_opts: [send_timeout: ms]` and adapter `:timeout`.
For Hackney, use top-level `:send_timeout` and `:recv_timeout`. Each cell
reports the elapsed time and byte count. The prompt controls finished the
upload with both timers at 160 ms. The order of the short timers was reversed
on the second pass.

| Path | Send 160, read 1,000 | Send 1,000, read 160 | What limited progress |
| --- | --- | --- | --- |
| Tesla Mint HTTP/1.1 | `Mint.TransportError` with `:timeout` at 162–163, 376,572 bytes | HTTP 200 at 401–404, all bytes | Blocked socket send |
| Tesla Mint HTTP/2 | HTTP 200 at 364–367, all bytes | `:timeout` at 162–163, 65,535 bytes | [Reading for window credit](../lib/tesla/adapter/mint.ex#L437-L501) |
| Tesla Hackney HTTP/2 | `:timeout` at 164–169, 65,535 bytes | HTTP 200 at 363–368, all bytes | [Sending DATA with no credit](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L4212-L4245) |

**Early response control.** Send a complete HTTP 413 with body `early`
60 ms into the stall. Keep the HTTP/1.1 read pause or withhold HTTP/2 credit.

| Path | What the caller observed |
| --- | --- |
| Mint HTTP/1.1 | The 160 ms send setting still failed in 162–324 ms after 326,616 bytes. With send 1,000 and read 160 the caller received 413 in 409–420 ms after the whole upload |
| Mint HTTP/2 | Received 413 at 62–70 ms after 65,535 bytes with either short timer. No more credit was needed |
| Hackney HTTP/2 | Timed out at 162–170 or 1,002–1,012 ms according to the send setting, after 65,535 bytes. Restoring credit at 360 ms with send 1,000 and read 160 exposed the 413 after all bytes at 363–364 ms |

A socket send limit cannot guarantee a bounded upload. An HTTP/2 wait can
involve a read, and an early response can arrive while sending is blocked.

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

**Compatibility decision.** Keep Gun's 1,000 ms and Mint's 2,000 ms native
waits. Replacing either with the middleware setting would silently extend
the time existing clients tolerate a stalled response, and could change
which error they receive. To allow a longer wait, configure the adapter and
middleware separately. For example, the following client allows the slow
headers above while keeping one 4,000 ms deadline across the task.

```elixir
Tesla.client(
  [{Tesla.Middleware.Timeout, timeout: 4_000}],
  {Tesla.Adapter.Mint, timeout: 4_000}
)
```

The same example works with `Tesla.Adapter.Gun`. A new packet or matching
message can restart the native wait. It cannot extend the caller deadline.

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
buffered with the headers can hide an ownership problem. For Mint and
Finch at the baseline revision, use native read limits when streaming. See
[the handoff tests](#stream-ownership-and-cleanup) for the local results.
A deadline covering an entire stream must stay active through consumption.

Req's `into: :self` returns a process-bound asynchronous body. Consume it in the
process that initiated the request. A callback or collectable instead runs
during the request. Hackney `async: true` returns a native handle after status
and headers, with no separate `after` clause in Tesla's header receive loop.
Httpc and Ibrowse have no equivalent lazy response-body mode implemented by
these Tesla adapters. See the reader comparisons below.

### Slow consumers and slow peers

The HTTP/1.1 server sent headers and `a` together, then `b` after either
60 or 360 ms. After receiving `a`, the consumer either requested the next
item immediately or slept for 480 ms. A separate observer checked the
socket owner, process stacks and queued messages during the pause.

With a 160 ms read limit every client returned `ab` for the 60 ms gap.
For the 360 ms gap, reading immediately timed out in 161–164 ms in all
cases. Pausing the consumer produced different results. Every 1,000 ms
control returned `ab`. Both trial orders agreed.

| Mode | Process waiting for input | 360 ms peer gap with a 480 ms consumer pause |
| --- | --- | --- |
| Req `into: :self` | Finch HTTP/1 worker reads and delivers to the initiating process | Error queued by 245 ms. Enumeration raised `Finch.TransportError` with `:timeout` |
| Tesla Finch `response: :stream` | Adapter task reads through Finch | Error queued by 245 ms. Enumeration raised `Tesla.Error` with `:timeout` |
| Tesla Hackney 4.15 `async: true`, direct | Connection process reads and sends messages to the initiating process | `{:hackney_response, ref, {:error, :timeout}}` queued by 245 ms |
| Tesla Mint `body_as: :stream`, passive | Consumer calls the socket read | `ab` at 481–482 ms. No read was pending during the pause |
| Tesla Gun `body_as: :stream` | Gun handles the socket. The consumer starts the [chunk wait](../lib/tesla/adapter/gun.ex#L165-L190) | `ab` at 481 ms. The final message was available when the consumer resumed |

The table uses no timeout middleware. In a separate direct Hackney control,
both `:recv_timeout` and the middleware limit were 1,000 ms. With `async: true`,
the task returned headers but the handle's process had exited. No body message
arrived in 1,001 ms in either run. Keep the asynchronous request and its
consumer in the same process when using this mode.

### Connection lifetime under load

**HTTP/1.1 reuse.** Make eight requests 40 ms apart, then hold one response
for 360 ms. Each request completed on the same connection even with an idle
limit of 160 ms. Wait 380 ms after release and compare the peer's connection
process on the next request. Repeat with a 2,000 ms limit in both orders.

| Setting | 160 ms | 2,000 ms |
| --- | --- | --- |
| Httpc profile `:keep_alive_timeout` | Old connection closed before the next request | Reused |
| Hackney 4.15 pool `:keepalive_timeout` | Old connection closed before the next request | Reused |
| Ibrowse application `:inactivity_timeout`, `max_sessions: 1` | A new connection served the request while the old one was shutting down. The old peer was gone by 802 ms | Reused |
| Finch `:conn_max_idle_time` | Old connection stayed open until checkout, then closed. The pool stayed alive | Reused |
| Finch `:pool_max_idle_time` | Pool unregistered but still alive at 380 ms. Checkout reused the connection. In a fresh trial after 1,500 ms both pool and socket were gone | Reused after 380 and 1,500 ms |

Use a single Finch pool with one connection. Observe both the registry entry
and the pool process. Finch 0.25 [allows a grace interval](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http1/pool.ex#L267-L299)
before stopping an idle pool. Ibrowse's default session count rotated
connections even in the long control, so the comparison fixes the count at one.

**HTTP/2 keepalive.** Count the server's PING acknowledgments during a
360 ms wait for headers, then during eight body parts 45 ms apart. Every
response completed. At 160 ms, Finch `http2: [ping_interval: 160]` produced
two pings during silence and none during traffic. Gun
`http2_opts: %{keepalive: 160}` produced two during each response. Both
2,000 ms controls produced zero. A ping interval does not cap a response.

**HTTP/2 connection age.** Warm one Finch 0.25 HTTP/2 connection, hold a
request for 360 ms and send six more GETs about 43 ms apart. With
`max_connection_age: 160` and zero jitter, requests before the age limit
used the original socket. During [draining](https://github.com/sneako/finch/blob/v0.25.0/lib/finch/http2/pool.ex#L538-L549),
new requests returned `%Finch.Error{reason: :pool_not_available}`. The held
request completed after 362–367 ms. A GET 50 ms later used a different
connection. With age 2,000 ms, all requests succeeded on the original
connection. These results are for one pool process with server settings
required before use.

## HTTPoison

HTTPoison has no built-in caller deadline. Its [1.8.2](https://github.com/edgurgel/httpoison/blob/v1.8.2/lib/httpoison/base.ex#L721-L735), [2.2.2](https://github.com/edgurgel/httpoison/blob/v2.2.2/lib/httpoison/base.ex#L743-L764),
[2.3.0](https://github.com/edgurgel/httpoison/blob/v2.3.0/lib/httpoison/base.ex#L766-L808) and [3.0.1](https://github.com/edgurgel/httpoison/blob/v3.0.1/lib/httpoison/base.ex#L763-L807) request builders prepend the same timeout
options to the list under `:hackney`. We tested 2.3.0 with Hackney 1.23.0
and 3.0.1 with Hackney 4.15.0. For 1.8.2 and 2.2.2 we inspected source only.

| HTTPoison option | Hackney receives | Effective default in ms | Precedence |
| --- | --- | --- | --- |
| `timeout: ms` | `:connect_timeout` | 8,000 | Overrides `hackney: [connect_timeout: ms]` |
| `hackney: [checkout_timeout: ms]` | `:checkout_timeout` | Connect timeout | Top-level `:checkout_timeout` had no effect |
| `recv_timeout: ms` | `:recv_timeout` | Direct 5,000. Fresh pooled HTTP/1.1 on 1.23 uses 5,000 and on 4.15 uses ∞ | Overrides `hackney: [recv_timeout: ms]` |

For example, these requests pass the same explicit settings to Hackney for
a buffered GET. Neither places an upper bound on the entire operation.

```elixir
HTTPoison.get(url, [], timeout: 2_000, recv_timeout: 10_000, hackney: [checkout_timeout: 500])

client = Tesla.client([], Tesla.Adapter.Hackney)

Tesla.get(client, url,
  opts: [adapter: [connect_timeout: 2_000, recv_timeout: 10_000, checkout_timeout: 500]]
)
```

Tesla's Hackney adapter passes options through. It does not translate
`:timeout` to `:connect_timeout`. HTTPoison's
[`HTTPoison.Request.to_curl/1`](https://github.com/edgurgel/httpoison/blob/v3.0.1/lib/httpoison.ex#L83-L90) renders `:recv_timeout` as `--max-time`.
That curl command can expire during a steady transfer that HTTPoison finishes.

### Setup and reuse

Each row changes one wait. We checked conflicting top-level and nested values
in both directions, using 160 and 1,000 ms. The [DNS and TCP fixtures](#dns-and-tcp)
ran with both pooled and direct connections. TCP used Elixir 1.18.6 on Linux
with a 2,400 ms control. TLS used a direct connection.

| HTTP/1.1 experiment | HTTPoison 2.3.0 | HTTPoison 3.0.1 |
| --- | --- | --- |
| Only pool slot busy for 360 ms, `timeout: 160` | `:checkout_timeout` at 161 | `:checkout_timeout` at 165 |
| Same, add `hackney: [checkout_timeout: 1_000]` | OK after release | OK after release |
| DNS held 360 ms, `timeout: 160` | OK after lookup | `:connect_timeout` at 262–283, no GET |
| Full TCP backlog, `timeout: 160` | `:connect_timeout` at 161 | `:connect_timeout` at 161–170 |
| TLS held 360 ms, `timeout: 160` | OK after handshake. [TLS upgrade](https://github.com/benoitc/hackney/blob/1.23.0/src/hackney_ssl.erl#L128-L136) omits the timeout | `:connect_timeout` at 161–162 |
| Headers delayed 5,500 ms, receive setting omitted | Direct and pooled expired near 5,000 | Direct expired near 5,000. Fresh pool succeeded |
| First GET sets `recv_timeout: 160`, next omits it and waits 360 ms for headers | OK after 361–362 | `:timeout` at 161 |

In the busy pool, the peer saw no second request on checkout failure.
`recv_timeout: 160` alone allowed both slow checkout and TLS. An explicit
`recv_timeout: 7_000` allowed the 5,500 ms delay in all direct and pooled
cases, both buffered and with `stream_to: self()`.

For the [reuse test](#reproduce-httpoison-connection-reuse) the peer served
both requests on one accepted socket. An explicit 1,000 on the second
request succeeded after 160 on the first. Reversing those values expired
on both versions. Omitting both succeeded. A fresh pool alone would miss
this difference.

### HTTPoison response delivery

We set `recv_timeout: 160`, delayed headers or paused after one body byte for
360 ms, then compared six bytes sent 60 ms apart. For HTTP/2 we forced the
protocol over TLS and checked stream IDs on the peer. The table records
delivery through the final body byte, including messages after the call
returned an `HTTPoison.AsyncResponse`.

| Path | Delayed headers | Steady body | Stalled body |
| --- | --- | --- | --- |
| HTTP/1.1, both versions, buffered | `:timeout` | OK | `:timeout` |
| HTTP/1.1, 2.3.0, `:stream_to` | `{:closed, :timeout}` | OK | `{:closed, :timeout}` |
| HTTP/1.1, 3.0.1, `:stream_to` | `:timeout` | OK | `:timeout` |
| HTTP/2, 3.0.1, buffered | `:timeout` | OK | `:timeout` |
| HTTP/2, 3.0.1, continuous `:stream_to` | OK after 360 | OK | OK after 360 |

The table shows the `:reason` from each `%HTTPoison.Error{}`. A buffered
call returned `{:error, error}`. Streaming delivered the error with the request ID.
Both HTTP/1.1 versions also accepted six 60 ms fragments of one unfinished
header. Changing `:timeout` alone did not limit the response.

- **HTTP/1.1 pull mode.** With `async: :once` and a read outstanding, stalls
  produced the same errors as continuous streaming. Pause the consumer for
  420 ms after the first byte with no outstanding pull and both versions
  finish on resumption. Continuous delivery already has the error queued.
  Hackney 1.23 needed a pull after status. Hackney 4.15 [sends status and
  headers together](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L2024-L2039).
  Pulling after both events left an extra read outstanding.
- **HTTP/2 continuous delivery.** Hackney 4.15 [arms the response timer
  for synchronous streams](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L4136-L4152).
  The async path completed through the same stall on both direct and pooled
  connections.
- **HTTP/2 pull mode.** With `async: :once` we called `HTTPoison.stream_next/1`
  after each event. Even with a prompt peer we received only status and
  headers within 1,500 ms at either receive setting. The test stopped
  waiting. HTTPoison reported no timeout. HTTPoison [forwards
  messages through another process](https://github.com/edgurgel/httpoison/blob/v3.0.1/lib/httpoison/base.ex#L763-L807), while Hackney [matches pulls to
  the receiving process](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_conn.erl#L4506-L4519).
  Direct Hackney delivered all six bytes when caller and receiver matched.
  Adding a forwarding process reproduced the missing body.

## Other HTTP clients

The same `:timeout` can mean a socket wait, a process call or a shared
budget across redirects. These are separate clients outside the Tesla
adapter list. The comparisons use their public request APIs. Hex marks
HTTPotion 3.2.0 and Mojito 0.7.12 as retired.

| Client and path | Setting and default in ms | What spends the budget |
| --- | --- | --- |
| [HTTPotion 3.2.0](https://github.com/unrelentingtech/httpotion/blob/v3.2.0/lib/httpotion.ex#L154-L158) on ibrowse 4.4.0 | `:timeout` 5,000, configurable with `:default_timeout` | [Final argument](https://github.com/unrelentingtech/httpotion/blob/v3.2.0/lib/httpotion.ex#L241-L246) to the direct or pooled worker request. Includes setup and response |
| HTTPotion | `ibrowse: [connect_timeout: ms, inactivity_timeout: ms]` | [Connect](https://github.com/cmullaparthi/ibrowse/blob/v4.4.0/src/ibrowse_http_client.erl#L775-L783) defaults to request timeout. [Inactivity during a request](https://github.com/cmullaparthi/ibrowse/blob/v4.4.0/src/ibrowse_http_client.erl#L2111-L2116) defaults to ∞ and restarts on connection activity |
| [Mojito 0.7.12](https://hex.pm/packages/mojito/0.7.12/files/lib/mojito/request/single.ex) on Mint 1.12.1, `pool: false` | `:timeout` 5,000 | Response wait after connect and send. Subtracts elapsed time between reads. Set `transport_opts: [timeout: ms]` separately for connect, default 30,000 |
| Mojito, [pooled](https://hex.pm/packages/mojito/0.7.12/files/lib/mojito/pool/poolboy/single.ex) | `:timeout` 5,000 | Checkout and remaining response wait. Setup can delay reporting expiry. Automatic pool selection can [retry checkout](https://hex.pm/packages/mojito/0.7.12/files/lib/mojito/pool/poolboy.ex) |
| [lhttpc 1.7.1](https://github.com/erlcloud/lhttpc/blob/1.7.1/src/lhttpc.erl#L428-L444) | Required fifth argument of `:lhttpc.request/6` | Wait for the worker, including pool, connect and body. [Stops the worker](https://github.com/erlcloud/lhttpc/blob/1.7.1/src/lhttpc.erl#L637-L648) on expiry. Separate [`:connect_timeout`](https://github.com/erlcloud/lhttpc/blob/1.7.1/src/lhttpc_client.erl#L149-L178) defaults to ∞ |
| [Fusco 0.1.1](https://github.com/esl/fusco/blob/8efc9e161bdf7099b2cc49684edc4a44bb2e2c85/src/fusco.erl#L196-L208) | Required last argument of `:fusco.request/6` or `:fusco.request/7` | Each [send](https://github.com/esl/fusco/blob/8efc9e161bdf7099b2cc49684edc4a44bb2e2c85/src/fusco.erl#L350-L356) and socket read. Worker call and default `:connect_timeout` use ∞. [Pool acquisition](https://github.com/esl/fusco/blob/8efc9e161bdf7099b2cc49684edc4a44bb2e2c85/src/fusco_cp.erl#L52-L75) uses a separate 5,000 |
| [MachineGun 0.1.8](https://github.com/petrohi/machine_gun/blob/0.1.8/lib/machine_gun.ex#L174-L188) on Gun 1.3.3 | `:pool_timeout` 1,000, `:request_timeout` 5,000 | [Poolboy checkout](https://github.com/petrohi/machine_gun/blob/0.1.8/lib/machine_gun.ex#L264-L280) then a [worker call](https://github.com/petrohi/machine_gun/blob/0.1.8/lib/machine_gun/worker.ex#L21-L44) including [lazy connection setup](https://github.com/petrohi/machine_gun/blob/0.1.8/lib/machine_gun/worker.ex#L236-L246). Group `:conn_opts` go to Gun. Request options override group timeout settings |
| [Shotgun 1.3.0](https://github.com/inaka/shotgun/blob/1.3.0/src/shotgun.erl#L252-L278) on Gun 2.9.0 | `:timeout` 5,000 on [open](https://github.com/inaka/shotgun/blob/1.3.0/src/shotgun.erl#L382-L400) and separately 5,000 on GET | Connection readiness, then a new state machine call. Buffered calls wait through the body |
| Shotgun, [async chunked GET](https://github.com/inaka/shotgun/blob/1.3.0/src/shotgun.erl#L537-L554) | `:timeout` 5,000, `:read_timeout` ∞ | Call through headers, then a [timer between chunks](https://github.com/inaka/shotgun/blob/1.3.0/src/shotgun.erl#L624-L640). With `Content-Length` the same async option still buffered the body |
| [jhn_stdlib 5.13.0](https://github.com/JanHenryNystrom/jhn_stdlib/blob/5.13.0/src/jhn_shttpc.erl#L592-L597), `:jhn_shttpc.get/2` | `:timeout` 5,000 or `:limit` as an absolute system time in ms | [Remaining time](https://github.com/JanHenryNystrom/jhn_stdlib/blob/5.13.0/src/jhn_shttpc.erl#L713-L831) across connect, write and reads. Explicit `:limit` wins, including `:infinity`. Automatic [redirects](https://github.com/JanHenryNystrom/jhn_stdlib/blob/5.13.0/src/jhn_shttpc.erl#L1068-L1098) keep the limit |

### Comparing response waits

Each timer under test used 160 ms. The HTTP/1.1 loopback peer paused
for 360 ms or sent six header fragments or body chunks 60 ms apart.
OK requires the entire body. Prompt and 1,000 ms controls passed.
MachineGun used Cowlib 2.16.1 because 2.7.3 did not compile on OTP 28.
Shotgun used Cowlib 2.24.0.

| Timer | Delayed headers | Unfinished header fragments | Steady body | Pause after byte one | Result on expiry |
| --- | --- | --- | --- | --- | --- |
| HTTPotion `:timeout` | Expired | Expired | Expired | Expired | `HTTPotion.ErrorResponse` with `"req_timedout"` |
| HTTPotion `:inactivity_timeout` | Expired | OK | OK | Expired | Same message |
| Mojito `:timeout`, direct and pooled | Expired | Expired | Expired | Expired | `Mojito.Error` with `:timeout` |
| lhttpc request argument | Expired | Expired | Expired | Expired | `{:error, :timeout}` |
| Fusco request argument | Expired | OK | OK | **200 with one byte** | `{:error, :timeout}` before headers. [Body decoder](https://github.com/esl/fusco/blob/8efc9e161bdf7099b2cc49684edc4a44bb2e2c85/src/fusco_protocol.erl#L518-L545) returns accumulated bytes after a read error |
| MachineGun `:request_timeout` | Expired | Expired | Expired | Expired | `MachineGun.Error` with `:request_timeout` |
| Shotgun `:timeout`, buffered | Expired | Expired | Expired | Expired | `{:error, {:timeout, {:gen_statem, :call, _}}}` |
| Shotgun `:timeout`, async chunked | Expired | Expired | OK | OK | Same call error |
| Shotgun `:read_timeout`, async chunked | OK | OK | OK | Expired | Monitored connection exited with `{:shutdown, :read_timeout}` |
| jhn_shttpc `:timeout` | Expired | Expired | Expired | Expired | `{:error, :timeout}` during a blocked read |

Fusco returned one of six bytes for both chunked and fixed-length responses.
Delaying the first body byte produced a successful empty body. Compare the
bytes to the fixture before treating HTTP 200 as success.

### Checkout, setup and cancellation

- **HTTPotion.** A 360 ms TLS delay with `timeout: 160` and a 1,000 ms
  connect limit returned `"req_timedout"` near 160 ms. The peer still saw
  the GET later. Swapping the limits returned `"timeout"` before handshake
  completion. Direct and pooled workers agreed.
- **Mojito.** With `timeout: 160` the same handshake succeeded directly.
  Pooled requests returned `:timeout` late at 363–365 ms. A 160 ms transport
  timeout stopped both before the GET. With one worker, no overflow and a 160 ms
  request limit, a pinned pool returned `:checkout_timeout` near 160 ms.
  Automatic selection succeeded when the slot freed at 240 ms and failed
  near 321 ms when held for 360 ms. A 100 ms checkout followed by a 100 ms
  response expired near 160 ms on both paths.
- **lhttpc, Fusco and MachineGun.** We held the only slot for 360 ms.
  At 160 ms lhttpc expired before any GET. Fusco and MachineGun succeeded
  with 160 ms for the request and a longer checkout wait.
  Setting MachineGun's `:pool_timeout` to 160 returned `:pool_timeout`
  without a GET. Keeping the slot occupied through the default checkout
  expired near 1,000 for MachineGun and 5,000 for Fusco.
- **Shotgun.** A 160 ms call timeout left the connection waiting for a
  response. After the delayed reply it returned to rest. In async mode
  the chunk callback ran after the caller received the timeout.
- **jhn_shttpc.** With defaults a 5,300 ms header delay expired at 5,000.
  With a 160 ms limit, a 100 ms TLS delay or 100 ms header delay alone
  succeeded. Combining them expired at 160 ms after the GET. A 360 ms
  handshake returned `:connect_timeout` before the GET. With `redirect: true`, two
  100 ms hops reached both peers but expired at 160 ms. The 1,000 ms control
  completed in about 201 ms. A `:limit` 1,000 ms ahead let a 200 ms exchange
  complete despite `timeout: 160`. Reversing those settings expired at 160.

## Wrappers and SDKs

An application can change the effective timeout before the HTTP client sees
the request. We called `OAuth2.Request.request/6` and the ExAws HTTP client
modules directly against loopback peers, without service calls or SDK retries.
The tests used Tesla at the [baseline](#code-paths), Hackney 4.15.0 and
Req 0.7.5 on Finch 0.25.0 over HTTP/1.1.

### Measured option precedence

In each row we delayed headers by 360 ms, sent six bytes 60 ms apart or
paused 360 ms after the first byte. Each request had a fresh peer.
We reversed the order and traced the options passed to Req and Hackney.

| Wrapper and backend | Setting | Delayed headers | Steady body | Stalled body |
| --- | --- | --- | --- | --- |
| [OAuth2 2.1.1](https://github.com/scrogson/oauth2/blob/v2.1.1/lib/oauth2/request.ex#L23-L44), default [Tesla Httpc](https://github.com/scrogson/oauth2/blob/v2.1.1/lib/oauth2/request.ex#L84-L93) | Call `recv_timeout: 160` | OK | OK | OK |
| OAuth2, Tesla Httpc | Call `timeout: 160` | Expired | Expired | Expired |
| OAuth2, Tesla Hackney | Call `timeout: 160` | OK | OK | OK |
| OAuth2, Tesla Hackney | Call `recv_timeout: 160` | Expired | OK | Expired |
| [ExAws 2.8.3, Hackney](https://github.com/ex-aws/ex_aws/blob/v2.8.3/lib/ex_aws/request/hackney.ex#L16-L25) | Application `:hackney_opts` with `recv_timeout: 160` | Expired | OK | Expired |
| ExAws, Hackney | Same, call `receive_timeout: 1_000` | Expired | OK | Expired |
| [ExAws 2.8.3, Req](https://github.com/ex-aws/ex_aws/blob/v2.8.3/lib/ex_aws/request/req.ex#L16-L61) | Application `:req_opts` with `receive_timeout: 160` | OK | OK | OK |
| ExAws, Req | Call `recv_timeout: 160` or `receive_timeout: 160` | Expired | OK | Expired |
| ExAws, Req | Call `recv_timeout: 160, receive_timeout: 1_000` | OK | OK | OK |

- OAuth2 merges call options over `client.request_opts` and passes the
  result to Tesla as adapter options. Httpc logged an invalid `:recv_timeout`
  and ignored it. Both adapters returned `%OAuth2.Error{reason: :timeout}`
  when their respective timers expired.
- ExAws prepends call options to Hackney's list. The first `:recv_timeout`
  wins. The application fallback is `[recv_timeout: 30_000]` when the list
  is absent. The response error was `{:error, %{reason: :timeout}}`.
- ExAws converts a call's `:recv_timeout` to `:receive_timeout` for Req.
  An explicit `:receive_timeout` wins. With neither key it inserts 30,000
  before merging the call over application settings. We observed **30,000**
  reaching `Req.request/1` despite the application's 160. Expiry returned
  `{:error, %{reason: %Req.TransportError{reason: :timeout}}}`.

### Source inspection only

These examples trace configuration to its next consumer. They do not extend
the measurements to other dependency versions or establish a default for the
whole ecosystem.

| Package | Where the setting goes | Consequence when switching clients |
| --- | --- | --- |
| [Neuron 5.1.0](https://hex.pm/packages/neuron/5.1.0/files/lib/neuron/connection/http.ex) | [`:connection_opts`](https://hex.pm/packages/neuron/5.1.0/files/lib/neuron/config_utils.ex) goes to `HTTPoison.post/4` | A per-call list replaces the configured list. `:timeout` selects connect |
| [Tentacat 2.5.0](https://github.com/edgurgel/tentacat/blob/v2.5.0/lib/tentacat.ex#L107-L126) | `raw_request/5` prepends application `:request_options` to the call options | HTTPoison sees the application value first for duplicate timeout keys |
| [Elasticsearch 1.1.0](https://github.com/danielberkompas/elasticsearch-elixir/blob/v1.1.0/lib/elasticsearch/api/http.ex#L9-L17) | Prepends request options to `:default_options` | HTTPoison sees the call value first |
| [Elastix 0.10.0](https://hex.pm/packages/elastix/0.10.0/files/lib/elastix/http.ex) and [http_client 0.2.5](https://hex.pm/packages/http_client/0.2.5/files/lib/http_client.ex) | Elastix merges options over `:httpoison_options`. http_client forwards arguments to its configured implementation | With HTTPoison the call can set `:timeout` and `:recv_timeout` separately |
| [httpoison_retry 1.1.0](https://hex.pm/packages/httpoison_retry/1.1.0/files/lib/httpoison/retry.ex) | Retries synchronous `:timeout` by default, sleeping 15,000 ms between calls | `:connect_timeout` and `:checkout_timeout` fall under `:retry_unknown_errors`, off by default. Each new call gets new timers |
| [HTTPStream 1.0.0](https://github.com/subvisual/http_stream/blob/v1.0.0/lib/http_stream/adapter/httpoison.ex#L18-L64) | HTTPoison in pull mode uses a 30,000 ms mailbox wait, configurable on the adapter | Expiry halts enumeration. Its [Mint adapter](https://github.com/subvisual/http_stream/blob/v1.0.0/lib/http_stream/adapter/mint.ex#L23-L41) reads with ∞ |
| [ReverseProxyPlug 3.0.5](https://github.com/tallarium/reverse_proxy_plug/blob/v3.0.5/lib/reverse_proxy_plug/http_client/adapters/httpoison.ex#L11-L38) | Forwarding cookies replaces HTTPoison's `:hackney` list. [Streaming with Tesla](https://github.com/tallarium/reverse_proxy_plug/blob/v3.0.5/lib/reverse_proxy_plug/http_client/adapters/tesla.ex#L26-L66) replaces `:adapter` with `[response: :stream]` | Both can discard nested timeouts. [Req](https://github.com/tallarium/reverse_proxy_plug/blob/v3.0.5/lib/reverse_proxy_plug/http_client/adapters/req.ex#L30-L46) merges options. [Finch](https://github.com/tallarium/reverse_proxy_plug/blob/v3.0.5/lib/reverse_proxy_plug/http_client/adapters/finch.ex#L20-L37) gets options at build time and no request timeout options at dispatch |
| [salemove_http_client 6.4.0](https://hex.pm/packages/salemove_http_client/6.4.0/files/lib/salemove/http_client.ex) | Tesla Finch defaults to `receive_timeout: 4_500` | [Pool configuration](https://hex.pm/packages/salemove_http_client/6.4.0/files/lib/salemove/http_client/application.ex) uses 1,500 for connect and 30,000 for connection idle |
| AnyHttp 0.6.3 | [Hackney](https://github.com/GRoguelon/any_http/blob/v0.6.3/lib/any_http/adapters/hackney.ex#L17-L29), [Httpc](https://github.com/GRoguelon/any_http/blob/v0.6.3/lib/any_http/adapters/httpc.ex#L58-L65) and [Req](https://github.com/GRoguelon/any_http/blob/v0.6.3/lib/any_http/adapters/req.ex#L21-L37) merge caller options over adapter defaults | Supply keys native to the selected client |
| Maxwell 2.4.0 | [Httpc](https://hex.pm/packages/maxwell/2.4.0/files/lib/maxwell/adapter/httpc.ex) recognizes `:timeout` and `:connect_timeout`. [Hackney](https://hex.pm/packages/maxwell/2.4.0/files/lib/maxwell/adapter/hackney.ex) receives the options list | [Ibrowse](https://hex.pm/packages/maxwell/2.4.0/files/lib/maxwell/adapter/ibrowse.ex) uses [`send_req/5`](https://github.com/cmullaparthi/ibrowse/blob/v4.4.0/src/ibrowse.erl#L333-L334), keeping the 30,000 ms final argument even with `:timeout` in the list |
| [erlcloud 3.8.3](https://github.com/erlcloud/erlcloud/blob/3.8.3/src/erlcloud_httpc.erl#L68-L111) | Passes one value as lhttpc's request argument, Httpc's `:timeout` or Hackney's `:recv_timeout` | Steady data can keep the Hackney request alive past that value |
| [AWS 1.0.17](https://github.com/aws-beam/aws-elixir/blob/v1.0.17/lib/aws/http_client/finch.ex#L23-L35) | Filters Finch options to `:pool_timeout`, `:receive_timeout`, `:request_timeout` and `:pool_strategy` | [Hackney](https://github.com/aws-beam/aws-elixir/blob/v1.0.17/lib/aws/http_client/hackney.ex#L10-L21) receives its native options. A Finch receive key has no translation |
| Swoosh 1.32.0 | [Finch](https://github.com/swoosh/swoosh/blob/v1.32.0/lib/swoosh/api_client/finch.ex#L56-L59) and [Req](https://github.com/swoosh/swoosh/blob/v1.32.0/lib/swoosh/api_client/req.ex#L42-L60) take `email.private[:client_options]` | [Hackney](https://github.com/swoosh/swoosh/blob/v1.32.0/lib/swoosh/api_client/hackney.ex#L35-L41) prefers `:hackney_options` over `:client_options` |
| [Goth 1.4.5](https://github.com/peburrows/goth/blob/v1.4.5/lib/goth.ex#L112-L135) | `Goth.fetch/2` uses 5,000 by default for the server call on a cache miss | [Finch options](https://github.com/peburrows/goth/blob/v1.4.5/lib/goth/token.ex#L535-L537) control the underlying HTTP request independently |
| [Sentry 14.3.0](https://github.com/getsentry/sentry-elixir/blob/14.3.0/lib/sentry/config.ex#L797-L826) | Finch request options default to `receive_timeout: 5_000`. [Hackney](https://github.com/getsentry/sentry-elixir/blob/14.3.0/lib/sentry/hackney_client.ex#L31-L51) gets `:hackney_pool_timeout` as pool `:timeout` | Hackney 4.15 uses that setting for [idle connection lifetime](https://github.com/benoitc/hackney/blob/4.15.0/src/hackney_pool.erl#L525-L533). Checkout takes `:checkout_timeout` on a request |
| [Stripity Stripe 3.3.3](https://github.com/code-corps/stripity_stripe/blob/v3.3.3/lib/stripe/api.ex#L32-L46) | Pool options configure idle lifetime. [Request options](https://github.com/code-corps/stripity_stripe/blob/v3.3.3/lib/stripe/api.ex#L207-L212) include `:hackney_opts` | The [retry predicate](https://github.com/code-corps/stripity_stripe/blob/v3.3.3/lib/stripe/api.ex#L465-L469) accepts both `:connect_timeout` and `:timeout` |
| [Bamboo 2.5.1](https://github.com/thoughtbot/bamboo/blob/v2.5.1/lib/bamboo/adapters/adapter_helper.ex#L1-L6) and [HTTPipe Hackney 0.11.0](https://github.com/davidantaramian/httpipe_adapters_hackney/blob/v0.11.0/lib/httpipe/adapters/hackney.ex#L10-L21) | Forward Hackney options | Use `:recv_timeout` for socket reads |
| [simple_httpc 0.1.0](https://hex.pm/packages/simple_httpc/0.1.0/files/lib/simple_httpc.ex) and [simplehttp 0.5.1](https://github.com/alexandrubagu/simplehttp/blob/v0.5.1/lib/simplehttp.ex#L139-L151) | Both use Httpc. The former defaults the HTTP options argument to `[timeout: 15_000]` | The latter copies `:timeout` and `:connect_timeout` only when supplied |
| [Ankh 0.17.0](https://github.com/lucacorti/ankh/blob/0.17.0/lib/ankh/http.ex#L65-L89) and [River 0.0.7](https://github.com/peburrows/river/blob/v0.0.7/lib/river/conn.ex#L73-L91) | Ankh passes `:timeout` to transport connect. River uses it in a receive loop | Both default to 5,000. A frame message restarts River's wait |
| [ehttpc 0.7.1](https://github.com/emqx/ehttpc/blob/0.7.1/src/ehttpc.erl#L153-L193) | Defaults to 5,000 per request attempt and two retries for ordinary errors. A finite worker call timeout includes 500 ms of extra time | Retries compute a fresh expiry. [Gun connect](https://github.com/emqx/ehttpc/blob/0.7.1/src/ehttpc.erl#L455-L478) has its own 5,000 ms default |
| [gleam_httpc 5.1.0](https://github.com/gleam-lang/httpc/blob/v5.1.0/src/gleam/httpc.gleam#L140-L149) and [gleam_hackney 1.4.0](https://github.com/gleam-lang/hackney/blob/v1.4.0/src/gleam_hackney_ffi.erl#L5-L9) | The former sets Httpc's `:timeout` from configuration, default 30,000 | The latter passes only `:with_body` to Hackney. No request timeout argument |

Historical Tesla packages also have different contracts.
[tesla_mojito 0.1.0](https://hex.pm/packages/tesla_mojito/0.1.0/files/lib/tesla_mojito.ex) targets [Tesla 1.2 and Mojito 0.1](https://hex.pm/packages/tesla_mojito/0.1.0/files/mix.exs).
Its pool clause matches exactly `[pool: true]`. Adding a timeout selects
a different clause. [tesla_timeout 0.1.1](https://hex.pm/packages/tesla_timeout/0.1.1/files/lib/tesla_timeout.ex) targets
[Tesla 0.7](https://hex.pm/packages/tesla_timeout/0.1.1/files/mix.exs) and waits 6,000 ms by default with `Task.await/2`.
Neither describes the current built-in middleware.

## Local regression results

The following results compare a local implementation with the baseline.
The implementation and its additional tests are outside this documentation
change. The [verification command](#verification) runs the baseline suite.

### Hackney receive limits

The experiment used the middleware deadline as the default receive limit
on Hackney 1.23 and direct 4.15 requests. With `timeout: :infinity`, that
removed Hackney's five-second limit. Explicit `:recv_timeout` values took
precedence. Use [the adapter option](#direct-hackney-requests) to allow a
longer idle period independently of the caller's deadline.

On pooled 4.15 connections the experiment left the shared receive setting
alone. Writing `:infinity` can remove a limit installed by another caller.
A pool can still carry an explicit setting from a previous request.

| Check | Observed with the local change |
| --- | --- |
| Direct, middleware 10,000, headers at 6,000 | HTTP 200 |
| Same middleware, client `recv_timeout: 100`, headers at 1,000 | `{:error, :timeout}` |
| Client 5,000, request 100, headers at 1,000 | `{:error, :timeout}` |
| Prompt request under a 500 ms deadline, then a 1,000 ms response on the same named pool without middleware | Both returned HTTP 200 |

The direct, override and sequential cases passed with both versions. For
the HTTP/2 regression, use Hackney 4.15 and wait for both requests on one
TLS connection with different stream IDs. Finish B first, send A's headers
and a body part, then pause A for 360 ms. Vary which request opens first.

| A limit | B setting | A opens first | B opens first |
| --- | --- | --- | --- |
| 160 | Omitted, no middleware | Expired | Expired |
| 160 | Omitted, middleware 1,000 | Expired | Expired |
| 160 | Explicit ∞ | Completed | Expired |
| 160 | Explicit 1,000 | Completed | Expired |
| 1,000 | Explicit 160 | Expired | Completed |

When the middleware set B's implicit limit to ∞, the test failed because A
completed when it opened first. Omitting the setting preserved A's timeout
in both orders. The mixed explicit controls still followed the last setting
written to the shared connection. This change cannot guarantee isolation
between explicit limits.

### Stream ownership and cleanup

Use a loopback peer that sends HTTP 200 headers immediately and waits for a
signal before sending the body. Make the caller send that signal only after
`Tesla.get/2` returns. This prevents buffered data from hiding a lost owner.

| Check | Observed with the local change |
| --- | --- |
| Mint active and passive streams, Finch streamed response | Full body reached the caller after nested timeout tasks returned |
| Consumer stops after the first partial chunk | The server observed the connection close without sending the rest |
| Caller exits with an unread response | The server observed closure |
| Middleware between two timeout tasks consumes the body | Full body reached that middleware |
| Mint `:chunks` | Delayed data remained readable and an already complete 204 needed no handoff |
| Gun `:reply_to` | Explicit callback received response and data messages and the caller consumed the body |
| Finch size-one HTTP/1 pool | A 100 ms streamed header wait expired while another request held the connection despite a 1,000 ms checkout limit |

In the [360 ms body delay comparison](#streams-after-the-middleware-returns),
the local Mint, Finch and Gun adapters all delivered the complete body
in 360–361 ms with a 160 ms middleware limit and a 1,000 ms native read
limit. The caller deadline ended when the stack returned headers. A
separate Finch test confirmed that a stalled peer still triggered the
native read timeout while the consumer was idle. The [asynchronous Hackney
control](#slow-consumers-and-slow-peers) uses a different API.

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
test run alone does not reproduce those experiments. To extend a table, record the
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

### Reproduce HTTPoison connection reuse

Save this as `reuse.exs` outside a Mix project. Run `elixir reuse.exs 2`
and `elixir reuse.exs 3` in separate VMs. The peer accepts exactly one
connection and reads both requests from it. A second connection cannot
silently turn this into a fresh-pool test. The historical dependency pins
are for this loopback comparison only. Hex reports security advisories for
Hackney 1.23.0.

```elixir
{poison, hackney} =
  case System.argv() do
    ["2"] -> {"2.3.0", "1.23.0"}
    ["3"] -> {"3.0.1", "4.15.0"}
  end

Mix.install([{:httpoison, poison}, {:hackney, hackney}])
:ok = :hackney_pool.start_pool(:reuse, prewarm_count: 0)
opts = [hackney: [pool: :reuse], proxy: nil, timeout: 1_000]

for second <- [[], [recv_timeout: 1_000]] do
  {:ok, listener} =
    :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, packet: :line])

  {:ok, port} = :inet.port(listener)
  url = "http://127.0.0.1:#{port}/"

  peer =
    Task.async(fn ->
      {:ok, conn} = :gen_tcp.accept(listener, 2_000)

      for delay <- [0, 360] do
        {:ok, "GET / HTTP/1.1\r\n"} = :gen_tcp.recv(conn, 0, 2_000)

        Stream.repeatedly(fn -> :gen_tcp.recv(conn, 0, 2_000) end)
        |> Enum.find(fn {:ok, line} -> line == "\r\n" end)

        Process.sleep(delay)
        :gen_tcp.send(conn, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
      end

      :gen_tcp.close(conn)
    end)

  {:ok, %{status_code: 200, body: "ok"}} = HTTPoison.get(url, [], [recv_timeout: 160] ++ opts)

  case HTTPoison.get(url, [], second ++ opts) do
    {:ok, %{status_code: 200, body: "ok"}} -> IO.inspect({second, :ok})
    {:error, %{reason: reason}} -> IO.inspect({second, reason})
  end

  Task.await(peer)
  :gen_tcp.close(listener)
end

:hackney_pool.stop_pool(:reuse)
```

Expect `{[], :ok}` on 2.3.0 and `{[], :timeout}` on 3.0.1. With an explicit
1,000 ms limit on the second request, both print `{[recv_timeout: 1000], :ok}`.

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
