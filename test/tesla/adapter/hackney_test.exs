defmodule Tesla.Adapter.HackneyTest do
  use ExUnit.Case

  use Tesla.AdapterCase, adapter: Tesla.Adapter.Hackney
  use Tesla.AdapterCase.Basic
  use Tesla.AdapterCase.Multipart
  use Tesla.AdapterCase.StreamRequestBody
  use Tesla.AdapterCase.Query

  use Tesla.AdapterCase.SSL,
    ssl_options: [
      verify: :verify_peer,
      cacertfile: Tesla.TestSupport.TLS.cacertfile()
    ]

  alias Tesla.Env

  test "get with `with_body: true` option" do
    request = %Env{
      method: :get,
      url: "#{@http}/ip"
    }

    assert {:ok, %Env{} = response} = call(request, with_body: true)

    assert response.status == 200
  end

  test "get with `with_body: true` option even when async" do
    request = %Env{
      method: :get,
      url: "#{@http}/ip"
    }

    assert {:ok, %Env{} = response} = call(request, with_body: true, async: true)
    assert response.status == 200
    assert is_reference(response.body) or is_pid(response.body)
  end

  @hackney_version :hackney |> Application.spec(:vsn) |> to_string()

  if Version.compare(@hackney_version, "4.0.0") == :lt do
    test "get with `:max_body` option" do
      body = String.duplicate("long response", 1000)

      request = %Env{
        method: :post,
        url: "#{@http}/post",
        body: body
      }

      assert {:ok, %Env{} = full_response} = call(request, with_body: true)
      assert {:ok, %Env{} = limited_response} = call(request, with_body: true, max_body: 100)
      assert full_response.status == 200
      assert limited_response.status == 200
      assert byte_size(limited_response.body) < byte_size(full_response.body)
    end
  end

  test "request timeout error" do
    request = %Env{
      method: :get,
      url: "#{@http}/delay/10",
      body: "test"
    }

    assert {:error, :timeout} = call(request, recv_timeout: 100)
  end

  describe "with Tesla.Middleware.Timeout" do
    @middleware [{Tesla.Middleware.Timeout, timeout: 10_000}]

    test "a longer middleware deadline preserves Hackney's default unless recv_timeout is set" do
      adapter = {Tesla.Adapter.Hackney, pool: false}
      client = Tesla.client(@middleware, adapter)
      unlimited = Tesla.client([{Tesla.Middleware.Timeout, timeout: :infinity}], adapter)
      url = "#{@http}/delay/6"
      default = Task.async(fn -> Tesla.get(client, url) end)
      no_deadline = Task.async(fn -> Tesla.get(unlimited, url) end)

      assert {:ok, %Env{status: 200}} =
               Tesla.get(client, url, opts: [adapter: [recv_timeout: 10_000]])

      assert {:error, :timeout} = Task.await(default, 10_000)
      assert {:error, :timeout} = Task.await(no_deadline, 10_000)
    end

    test "respects an explicit client receive timeout" do
      client = Tesla.client(@middleware, {Tesla.Adapter.Hackney, pool: false, recv_timeout: 100})

      assert {:error, :timeout} = Tesla.get(client, "#{@http}/delay/1")
    end

    test "a per-request receive timeout takes precedence over the client timeout" do
      client =
        Tesla.client(@middleware, {Tesla.Adapter.Hackney, pool: false, recv_timeout: 5_000})

      assert {:error, :timeout} =
               Tesla.get(client, "#{@http}/delay/1", opts: [adapter: [recv_timeout: 100]])
    end

    test "a later request on the same pool does not inherit the middleware timeout" do
      :ok = :hackney_pool.start_pool(__MODULE__, prewarm_count: 0)
      on_exit(fn -> :hackney_pool.stop_pool(__MODULE__) end)

      adapter = {Tesla.Adapter.Hackney, pool: __MODULE__}
      timed = Tesla.client([{Tesla.Middleware.Timeout, timeout: 500}], adapter)
      plain = Tesla.client([], adapter)

      assert {:ok, %Env{status: 200}} = Tesla.get(timed, "#{@http}/ip")
      assert {:ok, %Env{status: 200}} = Tesla.get(plain, "#{@http}/delay/1")
    end
  end

  # Hackney 4.8 added support for concurrent callers reading a shared HTTP/2 connection.
  if Version.match?(@hackney_version, ">= 4.8.0") do
    defmodule OverlapHandler do
      @behaviour :cowboy_handler

      def init(%{version: :"HTTP/2"} = req, owner) do
        send(owner, {:request, req.path, req.pid, req.streamid, self()})

        receive do
          :reply -> :ok
        after
          2_000 -> raise "missing response signal for #{req.path}"
        end

        req = :cowboy_req.stream_reply(200, %{}, req)
        :ok = :cowboy_req.stream_body("first", :nofin, req)

        if req.path == "/slow" do
          send(owner, :body_started)
          Process.sleep(360)
        end

        :ok = :cowboy_req.stream_body("last", :fin, req)
        {:ok, req, owner}
      end
    end

    test "a concurrent HTTP/2 request leaves another stream's receive timeout intact" do
      alias Tesla.TestSupport.TLS

      ref = make_ref()
      dispatch = :cowboy_router.compile([{:_, [{"/[...]", OverlapHandler, self()}]}])

      {:ok, _} =
        :cowboy.start_tls(
          ref,
          [ip: {127, 0, 0, 1}, port: 0, certfile: TLS.certfile(), keyfile: TLS.keyfile()],
          %{env: %{dispatch: dispatch}, protocols: [:http2]}
        )

      on_exit(fn -> :cowboy.stop_listener(ref) end)
      :ok = :hackney_pool.start_pool(__MODULE__, prewarm_count: 0)
      on_exit(fn -> :hackney_pool.stop_pool(__MODULE__) end)

      url = "https://127.0.0.1:#{:ranch.get_port(ref)}"

      opts = [
        pool: __MODULE__,
        protocols: [:http2],
        ssl_options: [verify: :verify_peer, cacertfile: TLS.cacertfile()]
      ]

      slow = Tesla.client([], {Tesla.Adapter.Hackney, [{:recv_timeout, 160} | opts]})

      for middleware <- [[], [{Tesla.Middleware.Timeout, timeout: 1_000}]] do
        fast = Tesla.client(middleware, {Tesla.Adapter.Hackney, opts})
        requests = [{"/slow", slow}, {"/fast", fast}]

        assert_timeout_during_overlap(url, requests)
        assert_timeout_during_overlap(url, Enum.reverse(requests))
      end
    end

    defp assert_timeout_during_overlap(url, requests) do
      streams =
        for {path, client} <- requests, into: %{} do
          task = Task.async(fn -> Tesla.get(client, url <> path) end)
          assert_receive {:request, ^path, conn, id, handler}, 1_000
          {path, {conn, id, handler, task}}
        end

      {conn, slow_id, slow_handler, pending} = streams["/slow"]
      assert {^conn, fast_id, fast_handler, prompt} = streams["/fast"]
      refute slow_id == fast_id

      send(fast_handler, :reply)
      assert {:ok, %Env{status: 200, body: "firstlast"}} = Task.await(prompt)
      send(slow_handler, :reply)
      assert_receive :body_started, 1_000
      assert {:error, :timeout} = Task.await(pending)
    end
  end

  test "stream request body: error" do
    body =
      Stream.unfold(5, fn
        0 -> nil
        3 -> {fn -> {:error, :fake_error} end, 2}
        n -> {to_string(n), n - 1}
      end)

    request = %Env{
      method: :post,
      url: "#{@http}/post",
      body: body
    }

    assert {:error, :fake_error} = call(request)
  end

  describe "streamed request bodies" do
    test "surfaces the error hackney reported when opening the request" do
      request = %Env{
        method: :post,
        url: "http://localhost:1/post",
        headers: [{"content-type", "text/plain"}],
        body: Stream.map(["ab"], & &1)
      }

      assert {:error, :econnrefused} = call(request)
    end

    test "stops reading the response body once `:max_body` is reached" do
      request = streamed_post(String.duplicate("long response", 1000))

      assert {:ok, %Env{} = full_response} = call(request)
      assert {:ok, %Env{} = limited_response} = call(request, max_body: 100)

      assert full_response.status == 200
      assert limited_response.status == 200
      assert byte_size(limited_response.body) < byte_size(full_response.body)
    end

    test "reads the whole response body when it stays under `:max_body`" do
      request = streamed_post(String.duplicate("long response", 1000))

      assert {:ok, %Env{} = full_response} = call(request)
      assert {:ok, %Env{} = limited_response} = call(request, max_body: 1_000_000)

      assert limited_response.body == full_response.body
    end

    test "surfaces the error hackney reported while reading the response body" do
      url = start_stalled_chunked_server()

      request = %Env{
        method: :post,
        url: url,
        headers: [{"content-type", "text/plain"}],
        body: Stream.map(["ab"], & &1)
      }

      assert {:error, :timeout} = call(request, max_body: 1_000_000, recv_timeout: 100)
    end
  end

  defp streamed_post(body) do
    %Env{
      method: :post,
      url: "#{@http}/post",
      headers: [{"content-type", "text/plain"}],
      body: Stream.map([body], & &1)
    }
  end

  # Answers with a chunked response that stops after the first chunk without
  # ever ending, so reading the body stalls part way through.
  defp start_stalled_chunked_server do
    {:ok, listen} =
      :gen_tcp.listen(0,
        ip: {127, 0, 0, 1},
        mode: :binary,
        packet: :raw,
        active: false,
        reuseaddr: true
      )

    {:ok, port} = :inet.port(listen)

    spawn_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listen, 5_000)
      {:ok, _request} = :gen_tcp.recv(socket, 0, 5_000)

      :gen_tcp.send(socket, [
        "HTTP/1.1 200 OK\r\n",
        "transfer-encoding: chunked\r\n\r\n",
        "5\r\nhello\r\n"
      ])

      Process.sleep(5_000)
    end)

    "http://127.0.0.1:#{port}/"
  end
end
