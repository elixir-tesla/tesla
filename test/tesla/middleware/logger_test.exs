defmodule Tesla.Middleware.LoggerTest do
  use ExUnit.Case, async: false

  defmodule Client do
    use Tesla

    plug Tesla.Middleware.Logger, format: "$query $url -> $status"

    adapter fn env ->
      env = Tesla.put_header(env, "content-type", "text/plain")

      case env.url do
        "/connection-error" ->
          {:error, :econnrefused}

        "/server-error" ->
          {:ok, %{env | status: 500, body: "error"}}

        "/client-error" ->
          {:ok, %{env | status: 404, body: "error"}}

        "/redirect" ->
          {:ok, %{env | status: 301, body: "moved"}}

        "/ok" ->
          {:ok, %{env | status: 200, body: "ok"}}
      end
    end
  end

  import ExUnit.CaptureLog

  describe "Logger" do
    setup do
      Logger.configure(level: :info)

      :ok
    end

    test "connection error" do
      log = capture_log(fn -> Client.get("/connection-error") end)
      assert log =~ "/connection-error -> error: :econnrefused"
    end

    test "server error" do
      log = capture_log(fn -> Client.get("/server-error") end)
      assert log =~ "/server-error -> 500"
    end

    test "client error" do
      log = capture_log(fn -> Client.get("/client-error") end)
      assert log =~ "/client-error -> 404"
    end

    test "redirect" do
      log = capture_log(fn -> Client.get("/redirect") end)
      assert log =~ "/redirect -> 301"
    end

    test "ok" do
      log = capture_log(fn -> Client.get("/ok") end)
      assert log =~ "/ok -> 200"
    end

    test "default encoding strategy www_form" do
      log = capture_log(fn -> Client.get("/ok", query: [test: "foo bar"]) end)
      assert log =~ "test=foo+bar"
    end

    test "encodes with specified strategy" do
      log =
        capture_log(fn ->
          Client.get("/ok", query: %{"test" => "foo bar"}, opts: [query_encoding: :rfc3986])
        end)

      assert log =~ "test=foo%20bar"
    end

    test "encodes nested maps" do
      log =
        capture_log(fn ->
          Client.get("/ok", query: %{filters: %{name: "foo", pagination: %{page: 2}}})
        end)

      assert log =~ "filters%5Bname%5D=foo"
      assert log =~ "filters%5Bpagination%5D%5Bpage%5D=2"
    end

    test "encodes with custom function" do
      log =
        capture_log(fn ->
          Client.get("/ok",
            query: [user_name: "John Smith"],
            opts: [query_encoding: &TestSupport.custom_query_encoder/1]
          )
        end)

      assert log =~ "user_name=John+Smith"
    end
  end

  describe "Debug mode" do
    setup do
      Logger.configure(level: :debug)
      :ok
    end

    test "ok with params" do
      log = capture_log(fn -> Client.get("/ok", query: %{"test" => "true"}) end)
      assert log =~ "Query: test: true"
    end

    test "ok with empty map params" do
      log = capture_log(fn -> Client.get("/ok", query: %{}) end)
      assert log =~ "(no query)"
    end

    test "ok with list params" do
      log = capture_log(fn -> Client.get("/ok", query: %{"test" => ["first", "second"]}) end)
      assert log =~ "Query: test[]: first"
      assert log =~ "Query: test[]: second"
    end

    test "ok with nested map params" do
      log =
        capture_log(fn ->
          Client.get("/ok",
            query: %{"filters" => %{"name" => "foo", "pagination" => %{"page" => 2}}}
          )
        end)

      assert log =~ "Query: filters[name]: foo"
      assert log =~ "Query: filters[pagination][page]: 2"
    end

    test "multipart" do
      mp = Tesla.Multipart.new() |> Tesla.Multipart.add_field("field1", "foo")
      log = capture_log(fn -> Client.post("/ok", mp) end)
      assert log =~ "boundary: #{mp.boundary}"
      assert log =~ inspect(List.first(mp.parts))
    end

    test "stream" do
      stream = Stream.map(1..10, fn i -> "chunk: #{i}" end)
      log = capture_log(fn -> Client.post("/ok", stream) end)
      assert log =~ "/ok -> 200"
      assert log =~ "Stream"
    end

    test "connection error dumps the request and the reason" do
      log = capture_log(fn -> Client.get("/connection-error", query: %{"test" => "true"}) end)

      assert log =~ ">>> REQUEST >>>"
      assert log =~ "Query: test: true"
      assert log =~ ~r/<<< RESPONSE ERROR <<<\n:econnrefused/
    end

    test "empty list body" do
      log = capture_log(fn -> Client.post("/ok", []) end)
      assert log =~ "(no body)"
    end

    test "stream given as a function" do
      stream =
        Stream.unfold(1, fn
          n when n <= 3 -> {"chunk: #{n}", n + 1}
          _n -> nil
        end)

      assert is_function(stream)

      log = capture_log(fn -> Client.post("/ok", stream) end)
      assert log =~ "/ok -> 200"
      assert log =~ "[Elixir.Stream]"
    end

    test "config at runtime" do
      client =
        Tesla.client([{Tesla.Middleware.Logger, debug: false}], fn env ->
          {:ok, %{env | body: "response"}}
        end)

      log = capture_log(fn -> Tesla.get(client, "/ok", query: %{"test" => "true"}) end)
      refute log =~ "Query: test: true"
    end
  end

  describe "Debug mode with custom structs" do
    # An example of such use case is google-elixir-apis

    setup do
      Logger.configure(level: :debug)
      :ok
    end

    defmodule CustomStruct do
      defstruct [:data]

      def call(env, next, _opts) do
        env = %{env | body: encode(env.body)}

        with {:ok, env} <- Tesla.run(env, next) do
          {:ok, %{env | body: decode(env.body)}}
        end
      end

      defp encode(%__MODULE__{data: body}), do: body
      defp decode(body), do: %__MODULE__{data: body}
    end

    defmodule CustomStructClient do
      use Tesla

      plug Tesla.Middleware.Logger
      plug CustomStruct

      adapter fn env -> {:ok, %{env | status: 200, body: "ok"}} end
    end

    test "when used with custom encoders" do
      body = %CustomStruct{data: "some data"}
      log = capture_log(fn -> CustomStructClient.post("/", body) end)
      assert log =~ "CustomStruct{data"
    end
  end

  describe "with log_level" do
    defmodule ClientWithLogLevel do
      use Tesla

      plug Tesla.Middleware.Logger, log_level: &log_level/1

      defp log_level(env) do
        cond do
          env.status == 404 -> :info
          true -> Tesla.Middleware.Logger.default_log_level(env)
        end
      end

      adapter fn env ->
        case env.url do
          "/bad-request" ->
            {:ok, %{env | status: 400, body: "bad request"}}

          "/not-found" ->
            {:ok, %{env | status: 404, body: "not found"}}

          "/ok" ->
            {:ok, %{env | status: 200, body: "ok"}}
        end
      end
    end

    test "not found" do
      log = capture_log(fn -> ClientWithLogLevel.get("/not-found") end)
      assert log =~ "[info] GET /not-found -> 404"
    end

    test "bad request" do
      log = capture_log(fn -> ClientWithLogLevel.get("/bad-request") end)
      assert log =~ "[error] GET /bad-request -> 400"
    end

    test "ok" do
      log = capture_log(fn -> ClientWithLogLevel.get("/ok") end)
      assert log =~ "[info] GET /ok -> 200"
    end
  end

  describe "with a preserialized query string" do
    setup do
      Logger.configure(level: :debug)
    end

    test "logs the query of a successful request" do
      adapter = fn env -> {:ok, %{env | status: 200, body: "ok"}} end
      client = Tesla.client([Tesla.Middleware.Logger], adapter)
      query = Tesla.OpenAPI.QueryString.raw!("color=blue,black&q=a+%2B+b")

      log = capture_log(fn -> assert {:ok, _env} = Tesla.get(client, "/ok", query: query) end)

      assert log =~ "Query: color=blue,black&q=a+%2B+b\n"
    end

    test "logs the query of a failed request" do
      client = Tesla.client([Tesla.Middleware.Logger], fn _env -> {:error, :econnrefused} end)
      query = Tesla.OpenAPI.QueryString.raw!("color=blue")

      log = capture_log(fn -> assert {:error, _} = Tesla.get(client, "/ok", query: query) end)

      assert log =~ "Query: color=blue\n"
    end
  end

  describe "with filter_headers" do
    setup do
      Logger.configure(level: :debug)
      middleware = [{Tesla.Middleware.Logger, filter_headers: ["authorization"]}]
      adapter = fn env -> {:ok, %{env | status: 200, body: "ok"}} end
      client = Tesla.client(middleware, adapter)
      %{client: client}
    end

    test "sanitizes given header values", %{client: client} do
      headers = [
        {"authorization", "Basic my-secret"},
        {"other-header", "is not filtered"}
      ]

      log = capture_log(fn -> Tesla.get(client, "/ok", headers: headers) end)

      assert log =~ "authorization: [FILTERED]"
      assert log =~ "other-header: is not filtered"
    end
  end

  describe "with metadata" do
    setup do
      middleware = [{Tesla.Middleware.Logger, metadata: [request_id: "abc123"]}]
      adapter = fn env -> {:ok, %{env | status: 200, body: "ok"}} end
      client = Tesla.client(middleware, adapter)
      %{client: client}
    end

    test "metadata is passed to the main log call", %{client: client} do
      log = capture_log([metadata: [:request_id]], fn -> Tesla.get(client, "/ok") end)
      assert log =~ "[info] request_id=abc123"
    end
  end

  describe "semantic log attributes (OpenTelemetry-style metadata)" do
    @capture_opts [
      metadata: [
        :request_id,
        :"http.request.method",
        :"http.request.resend_count",
        :"http.response.status_code",
        :"http.client.request.duration",
        :"url.full",
        :"url.scheme",
        :"server.address",
        :"server.port",
        :"error.type"
      ]
    ]

    setup do
      Logger.configure(level: :info)
      :ok
    end

    test "includes http and url attributes on success" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, [request_id: "r1"]}}],
          fn env -> {:ok, %{env | status: 201, body: "ok"}} end
        )

      log =
        capture_log(@capture_opts, fn ->
          Tesla.get(client, "https://api.example.com/v1/items", query: [page: 1])
        end)

      assert log =~ "request_id=r1"
      assert log =~ "http.request.method=GET"
      assert log =~ "http.response.status_code=201"
      assert log =~ "url.full=https://api.example.com/v1/items?page=1"
      assert log =~ "url.scheme=https"
      assert log =~ "server.address=api.example.com"
      assert log =~ "server.port=443"
      assert log =~ "http.client.request.duration="
      refute log =~ "error.type="
    end

    test "user overrides win over generated otel attributes" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, [{:"http.request.method", "OVERRIDE"}]}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/ok") end)

      assert log =~ "http.request.method=OVERRIDE"
      refute log =~ "http.request.method=GET"
    end

    test "relative URL skips server and scheme attributes" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/relative") end)

      assert log =~ "http.request.method=GET"
      assert log =~ "url.full=/relative"
      assert log =~ "http.response.status_code=200"
      refute log =~ "server.address="
    end

    test "non-binary URL skips the url attributes instead of crashing" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, ~c"/charlist") end)

      assert log =~ "GET /charlist -> 200"
      assert log =~ "http.request.method=GET"
      assert log =~ "http.response.status_code=200"
      refute log =~ "url.full="
      refute log =~ "url.scheme="
      refute log =~ "server.address="
      refute log =~ "server.port="
    end

    test "connection error includes error.type" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn _env -> {:error, :econnrefused} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "https://down.example/") end)

      assert log =~ "error.type=econnrefused"
      assert log =~ "http.request.method=GET"
      refute log =~ "http.response.status_code="
    end

    test "HTTP 4xx/5xx sets error.type to status code string" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 404, body: "not found"}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "https://api.example.com/x") end)

      assert log =~ "http.response.status_code=404"
      assert log =~ "error.type=404"
    end

    test "HTTP 2xx does not set error.type" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/ok") end)

      assert log =~ "http.response.status_code=200"
      refute log =~ "error.type="
    end

    test "unknown method is uppercased" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log(@capture_opts, fn -> Tesla.request(client, url: "/x", method: :propfind) end)

      assert log =~ "http.request.method=PROPFIND"
    end

    test "url.full includes query parameters" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log(@capture_opts, fn ->
          Tesla.get(client, "https://api.example.com/items", query: [page: 2, q: "test"])
        end)

      assert log =~ "url.full=https://api.example.com/items?page=2&q=test"
    end

    test "url.full redacts userinfo credentials" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log(@capture_opts, fn ->
          Tesla.get(client, "https://user:secret@api.example.com/data")
        end)

      assert log =~ "url.full=https://REDACTED:REDACTED@api.example.com/data"
    end

    test "resend count is included from retry opts" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log(@capture_opts, fn ->
          Tesla.get(client, "/ok", opts: [retry_count: 2])
        end)

      assert log =~ "http.request.resend_count=2"
    end

    test "resend count is omitted when not retrying" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/ok") end)

      refute log =~ "http.request.resend_count="
    end

    test "exception struct error uses module name" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn _env -> {:error, %RuntimeError{message: "boom"}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/err") end)

      assert log =~ "error.type=RuntimeError"
    end

    test "default port is inferred from scheme" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log(@capture_opts, fn ->
          Tesla.get(client, "http://plain.example.com/path")
        end)

      assert log =~ "server.port=80"
    end

    test "bare :otel emits attributes without overrides" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: :otel}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "https://api.example.com/ok") end)

      assert log =~ "http.request.method=GET"
      assert log =~ "http.response.status_code=200"
    end

    test "url.template is emitted when KeepRequest precedes PathParams" do
      client =
        Tesla.client(
          [
            Tesla.Middleware.KeepRequest,
            Tesla.Middleware.PathParams,
            {Tesla.Middleware.Logger, metadata: :otel}
          ],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log([metadata: [:"url.template"]], fn ->
          Tesla.get(client, "/users/:id", opts: [path_params: [id: "123"]])
        end)

      assert log =~ "url.template=/users/:id"
    end

    test "url.template is omitted without KeepRequest" do
      client =
        Tesla.client(
          [
            Tesla.Middleware.PathParams,
            {Tesla.Middleware.Logger, metadata: :otel}
          ],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log =
        capture_log([metadata: [:"url.template"]], fn ->
          Tesla.get(client, "/users/:id", opts: [path_params: [id: "123"]])
        end)

      refute log =~ "url.template="
    end

    test "status is omitted when the adapter did not set one" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, env} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "https://api.example.com/x") end)

      assert log =~ "http.request.method=GET"
      refute log =~ "http.response.status_code="
      refute log =~ "error.type="
    end

    test "server.port falls back to 80 for a scheme with no default port" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "custom://host.example/path") end)

      assert log =~ "url.scheme=custom"
      assert log =~ "server.address=host.example"
      assert log =~ "server.port=80"
    end

    test "string error reason is used as error.type verbatim" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn _env -> {:error, "adapter exploded"} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/err") end)

      assert log =~ "error.type=adapter exploded"
    end

    test "unrecognised error reason falls back to the generic error type" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: {:otel, []}}],
          fn _env -> {:error, {:closed, :during_body}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/err") end)

      assert log =~ "error.type=_OTHER"
    end

    test "default metadata is keyword list passthrough" do
      client =
        Tesla.client(
          [Tesla.Middleware.Logger],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/ok") end)

      refute log =~ "http.request.method="
    end

    test "keyword list metadata is passed through without otel attributes" do
      client =
        Tesla.client(
          [{Tesla.Middleware.Logger, metadata: [request_id: "x"]}],
          fn env -> {:ok, %{env | status: 200}} end
        )

      log = capture_log(@capture_opts, fn -> Tesla.get(client, "/ok") end)

      assert log =~ "request_id=x"
      refute log =~ "http.request.method="
    end
  end

  describe "with level" do
    defmodule ClientWithLevel do
      use Tesla

      plug Tesla.Middleware.Logger, level: &level/1

      defp level({:ok, env}) do
        cond do
          env.status == 404 -> :info
          env.status >= 500 -> :error
          true -> :debug
        end
      end

      defp level({:error, _reason}) do
        :warn
      end

      adapter fn env ->
        case env.url do
          "/connection-error" ->
            {:error, :econnrefused}

          "/server-error" ->
            {:ok, %{env | status: 500, body: "server error"}}

          "/not-found" ->
            {:ok, %{env | status: 404, body: "not found"}}

          "/ok" ->
            {:ok, %{env | status: 200, body: "ok"}}
        end
      end
    end

    test "connection error logs at warn level" do
      log = capture_log(fn -> ClientWithLevel.get("/connection-error") end)
      assert log =~ "[warning] GET /connection-error -> error: :econnrefused"
    end

    test "server error logs at error level" do
      log = capture_log(fn -> ClientWithLevel.get("/server-error") end)
      assert log =~ "[error] GET /server-error -> 500"
    end

    test "not found logs at info level" do
      log = capture_log(fn -> ClientWithLevel.get("/not-found") end)
      assert log =~ "[info] GET /not-found -> 404"
    end

    test "ok logs at debug level" do
      Logger.configure(level: :debug)
      log = capture_log(fn -> ClientWithLevel.get("/ok") end)
      assert log =~ "[debug] GET /ok -> 200"
    end
  end

  describe "with level as atom" do
    defmodule ClientWithFixedLevel do
      use Tesla

      plug Tesla.Middleware.Logger, level: :warn

      adapter fn env ->
        case env.url do
          "/any-request" ->
            {:ok, %{env | status: 200, body: "ok"}}
        end
      end
    end

    test "always logs at the specified level" do
      log = capture_log(fn -> ClientWithFixedLevel.get("/any-request") end)
      assert log =~ "[warning] GET /any-request -> 200"
    end
  end

  describe "with level as a non-warning atom" do
    defmodule ClientWithInfoLevel do
      use Tesla

      plug Tesla.Middleware.Logger, level: :info

      adapter fn env -> {:ok, %{env | status: 500, body: "error"}} end
    end

    test "logs at the given level even for a failing response" do
      Logger.configure(level: :info)
      log = capture_log(fn -> ClientWithInfoLevel.get("/server-error") end)
      assert log =~ "[info] GET /server-error -> 500"
    end
  end

  describe "with level returning :default" do
    defmodule ClientWithDeferredLevel do
      use Tesla

      plug Tesla.Middleware.Logger, level: &level/1

      defp level(_response), do: :default

      adapter fn env ->
        case env.url do
          "/ok" -> {:ok, %{env | status: 200, body: "ok"}}
          "/redirect" -> {:ok, %{env | status: 301, body: "moved"}}
          "/server-error" -> {:ok, %{env | status: 500, body: "error"}}
        end
      end
    end

    test ":default falls back to the status based level" do
      Logger.configure(level: :info)

      assert capture_log(fn -> ClientWithDeferredLevel.get("/ok") end) =~
               "[info] GET /ok -> 200"

      assert capture_log(fn -> ClientWithDeferredLevel.get("/redirect") end) =~
               "[warning] GET /redirect -> 301"

      assert capture_log(fn -> ClientWithDeferredLevel.get("/server-error") end) =~
               "[error] GET /server-error -> 500"
    end
  end

  describe "conflicting level options" do
    test "raises error when both :level and :log_level are provided" do
      assert_raise ArgumentError, "cannot provide both :log_level and :level options", fn ->
        client =
          Tesla.client(
            [
              {Tesla.Middleware.Logger,
               level: :info, log_level: &Tesla.Middleware.Logger.default_log_level/1}
            ],
            fn env ->
              {:ok, %{env | status: 200, body: "ok"}}
            end
          )

        Tesla.get(client, "/test")
      end
    end
  end

  describe "deprecation warning configuration" do
    test "log_level deprecation warning shows by default" do
      # Capture both log and warnings
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          client =
            Tesla.client(
              [
                {Tesla.Middleware.Logger, log_level: fn _env -> :info end}
              ],
              fn env -> {:ok, %{env | status: 200}} end
            )

          Tesla.get(client, "/test")
        end)

      assert output =~ ":log_level option is deprecated"
    end

    test "log_level with atom value still works (backward compatibility)" do
      Logger.configure(level: :debug)

      warning_output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          client =
            Tesla.client(
              [
                {Tesla.Middleware.Logger, log_level: :debug}
              ],
              fn env -> {:ok, %{env | status: 200}} end
            )

          log_output = capture_log(fn -> Tesla.get(client, "/test") end)
          assert log_output =~ "[debug] GET /test -> 200"
        end)

      assert warning_output =~ ":log_level option is deprecated"
    end

    test "log_level with atom value for warning levels" do
      warning_output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          client =
            Tesla.client(
              [
                {Tesla.Middleware.Logger, log_level: :warn}
              ],
              fn env -> {:ok, %{env | status: 200}} end
            )

          log = capture_log(fn -> Tesla.get(client, "/test") end)
          assert log =~ "[warning] GET /test -> 200"
        end)

      assert warning_output =~ ":log_level option is deprecated"
    end

    test "log_level with atom value handles error responses" do
      warning_output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          client =
            Tesla.client(
              [
                {Tesla.Middleware.Logger, log_level: :info}
              ],
              fn _env -> {:error, :connection_failed} end
            )

          log = capture_log(fn -> Tesla.get(client, "/test") end)
          assert log =~ "[error] GET /test -> error: :connection_failed"
        end)

      assert warning_output =~ ":log_level option is deprecated"
    end
  end

  alias Tesla.Middleware.Logger.Formatter

  defmodule CompileMod do
    def format(_req, _resp, _time) do
      "message"
    end
  end

  describe "Formatter: compile/1" do
    test "compile default format" do
      assert is_list(Formatter.compile(nil))
    end

    test "compile with function" do
      assert Formatter.compile(&CompileMod.format/3) == (&CompileMod.format/3)
    end

    test "compile with {mod, fun}" do
      assert Formatter.compile({CompileMod, :format}) == {CompileMod, :format}
    end

    test "comppile pattern" do
      assert Formatter.compile("$method $url => $status") == [:method, " ", :url, " => ", :status]
    end

    test "raise compile-time error when pattern not found" do
      assert_raise ArgumentError, fn ->
        Formatter.compile("$method $nope")
      end
    end
  end

  describe "Formatter: format/2" do
    setup do
      format = Formatter.compile("$method $url $query -> $status | $time")
      {:ok, format: format}
    end

    test "format error", %{format: format} do
      req = %Tesla.Env{method: :get, url: "/error"}
      res = {:error, :econnrefused}

      assert IO.chardata_to_string(Formatter.format(req, res, 200_000, format)) ==
               "GET /error  -> error: :econnrefused | 200.000"
    end

    test "format ok response", %{format: format} do
      req = %Tesla.Env{method: :get, url: "/ok"}
      res = {:ok, %Tesla.Env{method: :get, url: "/ok", status: 201}}

      assert IO.chardata_to_string(Formatter.format(req, res, 200_000, format)) ==
               "GET /ok  -> 201 | 200.000"
    end

    test "format query string", %{format: format} do
      req = %Tesla.Env{
        method: :get,
        url: "/get",
        query: [
          page: 1,
          sort: "desc",
          status: ["a", "b", "c"],
          user: [name: "Jon", age: 20]
        ]
      }

      res = {:ok, %Tesla.Env{method: :get, url: "/ok", status: 201}}

      assert IO.chardata_to_string(Formatter.format(req, res, 200_000, format)) ==
               "GET /get page=1&sort=desc&status%5B%5D=a&status%5B%5D=b&status%5B%5D=c&user%5Bname%5D=Jon&user%5Bage%5D=20 -> 201 | 200.000"
    end

    test "format with function" do
      assert Formatter.format(nil, nil, nil, &CompileMod.format/3) == "message"
    end

    test "format with {mod, fun}" do
      assert Formatter.format(nil, nil, nil, {CompileMod, :format}) == "message"
    end
  end
end
