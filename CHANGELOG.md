# Changelog

## [1.23.2](https://github.com/elixir-tesla/tesla/compare/v1.23.1...v1.23.2) (2026-12-30)


### Bug Fixes

* **decode-rels:** Read every Link header of a response ([#1010](https://github.com/elixir-tesla/tesla/issues/1010)) ([562ea89](https://github.com/elixir-tesla/tesla/commit/562ea89cb01a98df5585006bb52351c37c29e58f))

## [1.23.1](https://github.com/elixir-tesla/tesla/compare/v1.23.0...v1.23.1) (2026-12-30)


### Bug Fixes

* **adapter:** Accept enumerable functions as request body in httpc, ibrowse and mint ([629540c](https://github.com/elixir-tesla/tesla/commit/629540c4df7d617e26f8caf41e37ecb0e36466c5))
* **compression:** Accept zlib-framed deflate responses ([d6f8c0b](https://github.com/elixir-tesla/tesla/commit/d6f8c0bc0fa24643f9969c5881ba9b4825c80416))
* **compression:** Decode every valid gzip member ([6384e46](https://github.com/elixir-tesla/tesla/commit/6384e461813c6847a400ee521bb840484d16564b))
* **decode-rels:** Parse the Link header instead of raising on valid values ([3c22f5c](https://github.com/elixir-tesla/tesla/commit/3c22f5c6178cbd2a3ed9df3a082f7f2bf9fc79f8))
* **digest-auth:** Avoid answering unsupported authentication challenges ([6838e20](https://github.com/elixir-tesla/tesla/commit/6838e2097794f5f1539b7b89c85fa446be1ca7c5))
* **digest-auth:** Send opaque back and include the query in uri ([#994](https://github.com/elixir-tesla/tesla/issues/994)) ([ef9091d](https://github.com/elixir-tesla/tesla/commit/ef9091d323f8681a7f220b33198964a7f9239c1b))
* **finch:** Stop the request when the response stream is halted ([f9b30f9](https://github.com/elixir-tesla/tesla/commit/f9b30f9db8326001975502a1f24394d50ff578e7))
* **gun:** Ignore monitor messages of unrelated processes ([72ecfab](https://github.com/elixir-tesla/tesla/commit/72ecfab3506ba31fca73e488d25fe4ed30247b5c))
* **gun:** Send requests through http proxies with gun 2 and report failed tunnels ([f842f86](https://github.com/elixir-tesla/tesla/commit/f842f863ec6f8978b9a46a6a05e9e35576f0b8aa))
* **logger:** Handle preserialized query debug output ([43e0c3b](https://github.com/elixir-tesla/tesla/commit/43e0c3b5953f85099da3e8fd08f45eace14b9d24))
* **query:** Put query params in front of the url fragment ([3f2cc06](https://github.com/elixir-tesla/tesla/commit/3f2cc06dde1645738a0c3d84d43c146662913155))


### Documentation

* **hackney:** `Tesla.Middleware.Timeout` limits how long the caller waits. Set `:recv_timeout` separately to control how long Hackney waits for data. ([2e1cc04](https://github.com/elixir-tesla/tesla/commit/2e1cc047e1945fa60b144f2d4d94e0093dcad59f))

## [1.23.0](https://github.com/elixir-tesla/tesla/compare/v1.22.0...v1.23.0) (2026-11-08)


### Features

* **sse:** Reconnect event streams the way EventSource does ([#956](https://github.com/elixir-tesla/tesla/issues/956)) ([0774718](https://github.com/elixir-tesla/tesla/commit/0774718b5d3a58d4042833574a40982b78939046))


### Bug Fixes

* **follow-redirects:** Drop the request body on 303 and keep HEAD ([#953](https://github.com/elixir-tesla/tesla/issues/953)) ([0ba7beb](https://github.com/elixir-tesla/tesla/commit/0ba7bebd3eec3cda2ca2b3583923381516011814))
* **mint:** Include {:error, term()} in read_chunk/3 spec ([#951](https://github.com/elixir-tesla/tesla/issues/951)) ([a62fb9b](https://github.com/elixir-tesla/tesla/commit/a62fb9b52a6e7137f3645521434828e0e970c1c5))
* **mint:** Stop the unsupported scheme test from counting every atom in the VM ([#974](https://github.com/elixir-tesla/tesla/issues/974)) ([d2d045a](https://github.com/elixir-tesla/tesla/commit/d2d045aaeaa76096e472de37a3b873aa4fb9fa24))
* **sse:** Apply a retry field before its block is dispatched ([#968](https://github.com/elixir-tesla/tesla/issues/968)) ([dc8bea9](https://github.com/elixir-tesla/tesla/commit/dc8bea95342024ed6ae3becef274656c1b42a302))
* **sse:** Bound reconnects that yield no events ([#963](https://github.com/elixir-tesla/tesla/issues/963)) ([1f627b9](https://github.com/elixir-tesla/tesla/commit/1f627b9d89cbd30df66c2615d80f7af7be546a41))
* **sse:** Bound the server retry with a max_delay option ([#966](https://github.com/elixir-tesla/tesla/issues/966)) ([8827a3d](https://github.com/elixir-tesla/tesla/commit/8827a3d5aa9ddfbcaad316c2e20381210ff991d8))
* **sse:** Close a reconnecting body once when reading it fails ([#969](https://github.com/elixir-tesla/tesla/issues/969)) ([445ad60](https://github.com/elixir-tesla/tesla/commit/445ad6024c98966817c754790a816b648a873383))
* **sse:** Close the body of a rejected reconnection response ([#965](https://github.com/elixir-tesla/tesla/issues/965)) ([529757d](https://github.com/elixir-tesla/tesla/commit/529757d0c2cd404e55297591c1bc16a1c097f164))
* **sse:** Fail when a reconnecting body is enumerated twice ([#970](https://github.com/elixir-tesla/tesla/issues/970)) ([5bae2e4](https://github.com/elixir-tesla/tesla/commit/5bae2e49893e6f9c08f92ac2b9f9ea8d145d9223))
* **sse:** Follow the event stream interpretation rules ([#955](https://github.com/elixir-tesla/tesla/issues/955)) ([b330c8f](https://github.com/elixir-tesla/tesla/commit/b330c8f47d68fec1121a42a4644247b6e2895630))
* **sse:** Parse fields without a space after the colon instead of raising ([#954](https://github.com/elixir-tesla/tesla/issues/954)) ([81120f0](https://github.com/elixir-tesla/tesla/commit/81120f07f7b8f690f4527684bb2901a5aaf5f207))
* **sse:** Raise a read timeout instead of reconnecting ([#961](https://github.com/elixir-tesla/tesla/issues/961)) ([01d6b6e](https://github.com/elixir-tesla/tesla/commit/01d6b6e321c7ae24e9c670a001607f7e8ee51a88))
* **sse:** Raise Tesla.Error from failed Mint and Gun body streams ([#960](https://github.com/elixir-tesla/tesla/issues/960)) ([f97548c](https://github.com/elixir-tesla/tesla/commit/f97548cc42ba03297f8cf0284044009b5be02ebe))
* **sse:** Raise when the reconnecting stream gives up ([#964](https://github.com/elixir-tesla/tesla/issues/964)) ([1026a1f](https://github.com/elixir-tesla/tesla/commit/1026a1f9c9ee4d8f789ae436da8b8cee4f65dfd6))
* **sse:** Reconnect only GET requests ([#962](https://github.com/elixir-tesla/tesla/issues/962)) ([66cc59f](https://github.com/elixir-tesla/tesla/commit/66cc59f5c2b1f99331fb49b3b35e6832486d0169))
* **sse:** Seed the reconnect id from the request header ([#967](https://github.com/elixir-tesla/tesla/issues/967)) ([3ba5a77](https://github.com/elixir-tesla/tesla/commit/3ba5a77344935b0353494814dee24d8b94d61264))
* **sse:** Validate reconnect options before the request runs ([#959](https://github.com/elixir-tesla/tesla/issues/959)) ([c05e299](https://github.com/elixir-tesla/tesla/commit/c05e299775060aff78fe0c84b680b3712ac0496f))

## [1.22.0](https://github.com/elixir-tesla/tesla/compare/v1.21.3...v1.22.0) (2026-10-04)


### Features

* Add Tesla.SecretString to keep secrets out of inspect output ([#939](https://github.com/elixir-tesla/tesla/issues/939)) ([258d378](https://github.com/elixir-tesla/tesla/commit/258d37844c4fdb2efb22893f5ff9c07105cfa487))

## [1.21.3](https://github.com/elixir-tesla/tesla/compare/v1.21.2...v1.21.3) (2026-08-31)


### Bug Fixes

* **adapter:** Send the final chunk of a request body stream that halts ([#923](https://github.com/elixir-tesla/tesla/issues/923)) ([1758793](https://github.com/elixir-tesla/tesla/commit/17587932fa99ef3a59fbb2603217acbbc22da5b6))
* **gun-adapter:** Send socks proxy credentials gun can accept ([#934](https://github.com/elixir-tesla/tesla/issues/934)) ([4c3ec65](https://github.com/elixir-tesla/tesla/commit/4c3ec65412e391ce7a8545890917d288d57c426c))
* **httpc-adapter:** Let the multipart content type win over the request one ([#935](https://github.com/elixir-tesla/tesla/issues/935)) ([813dfee](https://github.com/elixir-tesla/tesla/commit/813dfee27a46c44a4293b71450aa4a8b8c458495))
* **mint:** Avoid failing large HTTP/2 uploads ([#842](https://github.com/elixir-tesla/tesla/issues/842)) ([b9d31ab](https://github.com/elixir-tesla/tesla/commit/b9d31ab577fec5de54db49a82b84fbc0b1296618))
* **retry:** Ignore Retry-After values that are not valid delay-seconds ([#920](https://github.com/elixir-tesla/tesla/issues/920)) ([d2e255d](https://github.com/elixir-tesla/tesla/commit/d2e255d5af17d72351f1e55fdec2f2f549da8de5))

## [1.21.2](https://github.com/elixir-tesla/tesla/compare/v1.21.1...v1.21.2) (2026-08-19)


### Bug Fixes

* **form-urlencoded:** Do not claim a content-type it did not encode ([#914](https://github.com/elixir-tesla/tesla/issues/914)) ([b250b50](https://github.com/elixir-tesla/tesla/commit/b250b501372233194b7894c61c30d3d2d8bfb8ef))

## [1.21.1](https://github.com/elixir-tesla/tesla/compare/v1.21.0...v1.21.1) (2026-08-17)


### Bug Fixes

* **finch-adapter:** Surface the reason a streamed response stopped ([#913](https://github.com/elixir-tesla/tesla/issues/913)) ([e1f6051](https://github.com/elixir-tesla/tesla/commit/e1f6051c759b4265cbb719dcd571b0a158ec0d39))
* **finch:** Unwrap error structs introduced by finch 0.22 ([#902](https://github.com/elixir-tesla/tesla/issues/902)) ([a833717](https://github.com/elixir-tesla/tesla/commit/a8337175a67d23962ceaec92ecb0cfd17356206b))

## [1.21.0](https://github.com/elixir-tesla/tesla/compare/v1.20.0...v1.21.0) (2026-08-01)


### Features

* add support for the HTTP QUERY method (RFC 10008) ([#896](https://github.com/elixir-tesla/tesla/issues/896)) ([c3b7bf5](https://github.com/elixir-tesla/tesla/commit/c3b7bf5a21c0e4d6cff6320d4b2498fe8d1d9e68))


### Bug Fixes

* **ci:** bump release workflow to OTP 28.5 ([#888](https://github.com/elixir-tesla/tesla/issues/888)) ([aa22331](https://github.com/elixir-tesla/tesla/commit/aa22331ce3ffc5d326d36dbe83b8b37828fea75f))
* **ci:** bump test matrix to OTP 28.5 ([#899](https://github.com/elixir-tesla/tesla/issues/899)) ([279f8bc](https://github.com/elixir-tesla/tesla/commit/279f8bc055ce66e8c3c00a0c927b1a915ab960c0))
* handle atom header keys in FollowRedirects header filtering ([#898](https://github.com/elixir-tesla/tesla/issues/898)) ([a3d6c94](https://github.com/elixir-tesla/tesla/commit/a3d6c94625bc7feb91af0842ab74067d54b13a50))
* silence compiler warnings on Elixir 1.20.1 ([#892](https://github.com/elixir-tesla/tesla/issues/892)) ([863d836](https://github.com/elixir-tesla/tesla/commit/863d8363f8613c4be7ae1f21b131c3d936177f79))

## [1.20.0](https://github.com/elixir-tesla/tesla/compare/v1.19.0...v1.20.0) (2026-06-05)


### Features

* support {:form,data} tagged body tuples ([#886](https://github.com/elixir-tesla/tesla/issues/886)) ([b1b3b80](https://github.com/elixir-tesla/tesla/commit/b1b3b800136a46821746c6897580d171fa2ea2f1))

## [1.19.0](https://github.com/elixir-tesla/tesla/compare/v1.18.3...v1.19.0) (2026-06-04)


### Features

* **finch-adapter:** Finch adapter will pass through all supported options ([#879](https://github.com/elixir-tesla/tesla/issues/879)) ([7609328](https://github.com/elixir-tesla/tesla/commit/7609328373b4e6da81c403fad4b8c68d615b6373))
* **form-urlencoded:** support nested bodies via :brackets option ([#878](https://github.com/elixir-tesla/tesla/issues/878)) ([f7142e8](https://github.com/elixir-tesla/tesla/commit/f7142e87b9287db63c187b567cad7bdf5c9e6fbe))

## [1.18.3](https://github.com/elixir-tesla/tesla/compare/v1.18.2...v1.18.3) (2026-06-02)

> #### Important {: .error}
>
> Please be careful using `:hackney` it is recommended to actually test the
> application before assuming we did not introduce any breaking changes.
> Also, be aware of the security vulnerabilities we have fixed in this release.
> Some of them may cause some unexpected behavior from the middleware depending
> on the assumptions made by the caller.

### Features

* **hackney:** support hackney 4.x ([#880](https://github.com/elixir-tesla/tesla/issues/880)) ([c91639b](https://github.com/elixir-tesla/tesla/commit/c91639b5c8644f810be1281d229e23c445afaa6a))

### Security CVE

- CVE-2026-48598 - Multipart part smuggling via unescaped `content-disposition` values
- CVE-2026-48597 - Atom exhaustion via untrusted URL scheme
- CVE-2026-48596 - CRLF injection in request `Content-Type` header via `add_content_type_param`
- CVE-2026-48595 - Authorization header leaks on cross-origin redirect via case-sensitive filtering
- CVE-2026-48594 - Decompression bomb on response body

## [1.18.2](https://github.com/elixir-tesla/tesla/compare/v1.18.1...v1.18.2) (2026-05-15)


### Bug Fixes

* **builder:** include :assigns and :private in request option type ([#876](https://github.com/elixir-tesla/tesla/issues/876)) ([f5834c1](https://github.com/elixir-tesla/tesla/commit/f5834c1b396ebf38a5412a397e05d538026f7dab))

## [1.18.1](https://github.com/elixir-tesla/tesla/compare/v1.18.0...v1.18.1) (2026-05-14)


### Bug Fixes

* **path-params:** raise on missing required path parameter values ([#874](https://github.com/elixir-tesla/tesla/issues/874)) ([a1dd44b](https://github.com/elixir-tesla/tesla/commit/a1dd44b237a91b0510a6ba48f359f32a12b0b02d))

## [1.18.0](https://github.com/elixir-tesla/tesla/compare/v1.17.0...v1.18.0) (2026-05-14)


### Features

* **openapi:** add response wrapper macro ([#872](https://github.com/elixir-tesla/tesla/issues/872)) ([f824d67](https://github.com/elixir-tesla/tesla/commit/f824d672ea4524f4bba77ac3a2ea401dc7558b95))
* **openapi:** split header and cookie params ([#865](https://github.com/elixir-tesla/tesla/issues/865)) ([898bd1a](https://github.com/elixir-tesla/tesla/commit/898bd1adbf6f7067220e9084c23f85c1b2de7695))
* **path-params:** separate definitions from values ([#860](https://github.com/elixir-tesla/tesla/issues/860)) ([3639c9a](https://github.com/elixir-tesla/tesla/commit/3639c9a5e0b1303bfb305aad1dba45922e01694a))
* **path-params:** support precompiled path templates ([#859](https://github.com/elixir-tesla/tesla/issues/859)) ([a8878a0](https://github.com/elixir-tesla/tesla/commit/a8878a09d203c6972970155a1696cc6483a2b114))
* **query-params:** separate definitions from values ([#862](https://github.com/elixir-tesla/tesla/issues/862)) ([08f4d87](https://github.com/elixir-tesla/tesla/commit/08f4d8769bb990bc2dea3e8f9869ee8f62bee705))
* **query:** support API-specific query serialization ([#843](https://github.com/elixir-tesla/tesla/issues/843)) ([9b95efb](https://github.com/elixir-tesla/tesla/commit/9b95efb0d725b30a57643953f885edc4c9ca28b9))
* support OpenAPI-friendly cookie params ([#857](https://github.com/elixir-tesla/tesla/issues/857)) ([25bcf3c](https://github.com/elixir-tesla/tesla/commit/25bcf3c2d6f2a0ad6d2f700889ada0fe953b1351))
* support OpenAPI-friendly header params ([#853](https://github.com/elixir-tesla/tesla/issues/853)) ([2ec5539](https://github.com/elixir-tesla/tesla/commit/2ec5539ddd5838a7a07b3435b8b5808a55506420))
* support OpenAPI-friendly path params ([#851](https://github.com/elixir-tesla/tesla/issues/851)) ([0837672](https://github.com/elixir-tesla/tesla/commit/083767247780c4fc544c621ae1a14f46d8f8ad9a))
* support OpenAPI-friendly query params ([#852](https://github.com/elixir-tesla/tesla/issues/852)) ([7a1b582](https://github.com/elixir-tesla/tesla/commit/7a1b5826e6ab736d68824d2c278c57a225bed517))
* support OpenAPI-friendly query strings ([#858](https://github.com/elixir-tesla/tesla/issues/858)) ([a979142](https://github.com/elixir-tesla/tesla/commit/a979142b52b96822bde15751fa7e6cc916b58d20))


### Bug Fixes

* **gun:** keep timeout-wrapped streams readable ([#847](https://github.com/elixir-tesla/tesla/issues/847)) ([8a8ba74](https://github.com/elixir-tesla/tesla/commit/8a8ba747b06ab0f4487de8c584a335e9341e7ab0))
* **mint:** avoid crashes on HTTP/2 request resets ([#846](https://github.com/elixir-tesla/tesla/issues/846)) ([6a42469](https://github.com/elixir-tesla/tesla/commit/6a424699ab63e7413861cbda2d5824715340d6cc))

## [1.17.0](https://github.com/elixir-tesla/tesla/compare/v1.16.0...v1.17.0) (2026-04-18)


### Features

* Add :metadata option to Logger middleware ([#829](https://github.com/elixir-tesla/tesla/issues/829)) ([38e209a](https://github.com/elixir-tesla/tesla/commit/38e209a5a370160a723eb7a69665befdf9978b1a))
* add `assigns` and `private` fields to `Tesla.Env` ([#836](https://github.com/elixir-tesla/tesla/issues/836)) ([b8b622c](https://github.com/elixir-tesla/tesla/commit/b8b622ca1cd3104fd5d437bb3245d865d6af0b37))
* **client:** add put_middleware/2, replace_middleware!/3, update_middleware!/3, and insert_middleware!/4 ([#840](https://github.com/elixir-tesla/tesla/issues/840)) ([fa755c9](https://github.com/elixir-tesla/tesla/commit/fa755c97a24dbb4d542cffdad1bba8222053dbe1))
* **client:** add update_middleware/2 to transform middleware list ([#523](https://github.com/elixir-tesla/tesla/issues/523)) ([0689e64](https://github.com/elixir-tesla/tesla/commit/0689e64a3689bdbcb2a5921c1f3a1b32fb7f64c8))
* **logger:** emit url.template from KeepRequest preserved URL ([#839](https://github.com/elixir-tesla/tesla/issues/839)) ([544e1d7](https://github.com/elixir-tesla/tesla/commit/544e1d7473e54030315553a6534d7e291250009d))
* **logger:** semantic OTel metadata and legacy mode ([#838](https://github.com/elixir-tesla/tesla/issues/838)) ([aae0866](https://github.com/elixir-tesla/tesla/commit/aae0866c4e200858eb29789056bc90824c580be9))


### Bug Fixes

* avoid soft-deprecated warning logs when compiling tesla itself ([#834](https://github.com/elixir-tesla/tesla/issues/834)) ([ab82264](https://github.com/elixir-tesla/tesla/commit/ab822644006666702e1820625c96c60023a2a3e1))
* dialyzer spec for mock opts ([#831](https://github.com/elixir-tesla/tesla/issues/831)) ([440ec4e](https://github.com/elixir-tesla/tesla/commit/440ec4e442db3541b10f63a3da6235a5239fdab8))
* enhance response handling in Mint adapter ([#803](https://github.com/elixir-tesla/tesla/issues/803)) ([a672177](https://github.com/elixir-tesla/tesla/commit/a6721774e226ae48a9e3fc10f6592b595d5cde2f))
* include caller module name in `use Tesla` deprecation warning ([#832](https://github.com/elixir-tesla/tesla/issues/832)) ([b8fb158](https://github.com/elixir-tesla/tesla/commit/b8fb158f1ef5e2bebad7fd3b207738b1f4a3b9f6))
* **mint:** avoid active-mode message races without breaking reused connections ([#812](https://github.com/elixir-tesla/tesla/issues/812)) ([d812f54](https://github.com/elixir-tesla/tesla/commit/d812f543c905f53326899f38f687153f77551c44))

## [1.16.0](https://github.com/elixir-tesla/tesla/compare/v1.15.3...v1.16.0) (2026-01-01)


### Features

* add strict policy option for enforcing base URL ([#817](https://github.com/elixir-tesla/tesla/issues/817)) ([e476093](https://github.com/elixir-tesla/tesla/commit/e4760935caaca6f50b6e36a03ed3a5608eddb43f))
* support function streams in multipart handling ([#801](https://github.com/elixir-tesla/tesla/issues/801)) ([dd8b206](https://github.com/elixir-tesla/tesla/commit/dd8b206df618ec54082294d924eb15b0a8aafcb7)), closes [#648](https://github.com/elixir-tesla/tesla/issues/648)


### Bug Fixes

* DecompressResponse middleware for multiple encodings and keep updated content-length header ([#809](https://github.com/elixir-tesla/tesla/issues/809)) ([288699e](https://github.com/elixir-tesla/tesla/commit/288699e8f597e41ff07d8f620c21afb03ca69dd0))
* Handle breaking change in Finch.stream API ([#813](https://github.com/elixir-tesla/tesla/issues/813)) ([ce5ea80](https://github.com/elixir-tesla/tesla/commit/ce5ea80e8a244c7e15c9c4beb2a51ad55f332fe0))
* Handle errors in streaming responses ([#819](https://github.com/elixir-tesla/tesla/issues/819)) ([e7806bf](https://github.com/elixir-tesla/tesla/commit/e7806bf8252e4f05b3e2e64aab587ea20b03a9a9))
* Use Version module to check finch version ([#814](https://github.com/elixir-tesla/tesla/issues/814)) ([56f9568](https://github.com/elixir-tesla/tesla/commit/56f956818aa667c480171559c2897a8827256f28))

## [1.15.3](https://github.com/elixir-tesla/tesla/compare/v1.15.2...v1.15.3) (2025-07-30)


### Bug Fixes

* Avoid crash then gzip-decompressing empty body ([#796](https://github.com/elixir-tesla/tesla/issues/796)) ([5bc9b82](https://github.com/elixir-tesla/tesla/commit/5bc9b82823b3238257619ea3d67f0985a3707d2b))

## [1.15.2](https://github.com/elixir-tesla/tesla/compare/v1.15.1...v1.15.2) (2025-07-23)


### Bug Fixes

* suppress deprecation warning for :log_level option ([#794](https://github.com/elixir-tesla/tesla/issues/794)) ([478c16e](https://github.com/elixir-tesla/tesla/commit/478c16e79c7bad32bd70ffe51f52ad9dae071af6))
* suppress deprecation warning for :log_level option based on configuration ([478c16e](https://github.com/elixir-tesla/tesla/commit/478c16e79c7bad32bd70ffe51f52ad9dae071af6))

## [1.15.1](https://github.com/elixir-tesla/tesla/compare/v1.15.0...v1.15.1) (2025-07-23)


### Bug Fixes

* legacy log level handling to support atom values for backward compatibility ([5029174](https://github.com/elixir-tesla/tesla/commit/5029174d646a6f1d63088a8a947b4b44fb30b55f))

## [1.15.0](https://github.com/elixir-tesla/tesla/compare/v1.14.3...v1.15.0) (2025-07-22)


### Features

* add logging options to use `:level` instead of deprecated `:log_level` ([#779](https://github.com/elixir-tesla/tesla/issues/779)) ([ffc3609](https://github.com/elixir-tesla/tesla/commit/ffc36097409175f2e9b15abaffde29e8c3b52fe7))


### Bug Fixes

* Handle non-list term being emitted from Stream.chunk_while in SSE ([#788](https://github.com/elixir-tesla/tesla/issues/788)) ([0e9cf8d](https://github.com/elixir-tesla/tesla/commit/0e9cf8d30a8b3a4431bc69d2382afde2903f2499))

## [1.14.3](https://github.com/elixir-tesla/tesla/compare/v1.14.2...v1.14.3) (2025-06-02)


### Bug Fixes

* Handle carriage return \r line terminators in SSE ([1efe6e3](https://github.com/elixir-tesla/tesla/commit/1efe6e3fb426950697f4fcd7cda2bf9197ea4477))
* handle carriage return \r line terminators in SSE ([#772](https://github.com/elixir-tesla/tesla/issues/772)) ([1efe6e3](https://github.com/elixir-tesla/tesla/commit/1efe6e3fb426950697f4fcd7cda2bf9197ea4477))
* Handle named ancestors in Tesla.Mock ([#774](https://github.com/elixir-tesla/tesla/issues/774)) ([6cf380e](https://github.com/elixir-tesla/tesla/commit/6cf380e56ce04308a96d94c814e211aef063cf76))

## [1.14.2](https://github.com/elixir-tesla/tesla/compare/v1.14.1...v1.14.2) (2025-05-02)


### Bug Fixes

* bring back searching for mocks in ancestors ([#771](https://github.com/elixir-tesla/tesla/issues/771)) ([601e7b6](https://github.com/elixir-tesla/tesla/commit/601e7b69714acf63a6800945f66fa79a21d7d823))
* fix race condition in Tesla.Mock.agent_set ([8cf7745](https://github.com/elixir-tesla/tesla/commit/8cf7745179088ea96f5b4c7f2f05b2b7046b5677))
* handle HTTP response trailers when use Finch + stream ([#767](https://github.com/elixir-tesla/tesla/issues/767)) ([727cb0f](https://github.com/elixir-tesla/tesla/commit/727cb0f18369e7d307df5c051b2060c07477586a))
* move regexes out of module attributes to fix compatibility with OTP 28 ([#763](https://github.com/elixir-tesla/tesla/issues/763)) ([1196bc6](https://github.com/elixir-tesla/tesla/commit/1196bc600e30d0d9e38d72fcc6ccf1863054bb33))

## [1.14.1](https://github.com/elixir-tesla/tesla/compare/v1.14.0...v1.14.1) (2025-02-22)


### Bug Fixes

* add basic Hackney 1.22 support: {:connect_error, _} ([#754](https://github.com/elixir-tesla/tesla/issues/754)) ([127db9f](https://github.com/elixir-tesla/tesla/commit/127db9f0f4632cf290ce76d61bd1407367676266)), closes [#753](https://github.com/elixir-tesla/tesla/issues/753)

## [1.14.0](https://github.com/elixir-tesla/tesla/compare/v1.13.2...v1.14.0) (2025-02-03)


### Features

* release-please and conventional commit ([#719](https://github.com/elixir-tesla/tesla/issues/719)) ([c9f6a1c](https://github.com/elixir-tesla/tesla/commit/c9f6a1c917d707e849d51a09557b453a8f9f012f))
* support retry-after header in retry middleware ([#639](https://github.com/elixir-tesla/tesla/issues/639)) ([86ad37d](https://github.com/elixir-tesla/tesla/commit/86ad37dec511ca00047a2640510a4c6c92acf636))
* Tesla.Middleware.JSON: Add support for Elixir 1.18's JSON module ([#747](https://github.com/elixir-tesla/tesla/issues/747)) ([1413167](https://github.com/elixir-tesla/tesla/commit/1413167f5408585405b8812f307897a6501b693a))


### Bug Fixes

* mocks for supervised tasks ([#750](https://github.com/elixir-tesla/tesla/issues/750)) ([2f6b2a6](https://github.com/elixir-tesla/tesla/commit/2f6b2a646c9bff3888b7aa0f4fc4440a2b5c97ee))
