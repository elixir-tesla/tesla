defmodule Tesla.Adapter.FinchTest do
  use ExUnit.Case

  @finch_name MyFinch

  use Tesla.AdapterCase, adapter: {Tesla.Adapter.Finch, [name: @finch_name]}
  use Tesla.AdapterCase.Basic
  use Tesla.AdapterCase.Multipart
  use Tesla.AdapterCase.StreamRequestBody
  use Tesla.AdapterCase.StreamResponseBody
  use Tesla.AdapterCase.SSL
  use Tesla.AdapterCase.Query

  setup do
    opts = [
      name: @finch_name,
      pools: %{
        @https => [
          conn_opts: [
            transport_opts: [cacertfile: Tesla.TestSupport.TLS.cacertfile()]
          ]
        ]
      }
    ]

    start_supervised!({Finch, opts})
    :ok
  end

  test "Delay request" do
    request = %Env{
      method: :head,
      url: "#{@http}/delay/1"
    }

    assert {:error, :timeout} = call(request, receive_timeout: 100)
  end

  test "Delay request with stream" do
    request = %Env{
      method: :head,
      url: "#{@http}/delay/1"
    }

    assert {:error, :timeout} = call(request, receive_timeout: 100, response: :stream)
  end

  test "Stream request handles errors without raising CaseClauseError" do
    # This test verifies that streaming errors (like proxy 403) are properly
    # handled in the callback and receive blocks instead of raising CaseClauseError.
    # Before the fix, an error during streaming would cause:
    #   (CaseClauseError) no case clause matching: {:error, error, nil}

    {:ok, listen} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(listen)
    :ok = :gen_tcp.close(listen)

    assert {:error, :econnrefused} =
             Tesla.Adapter.Finch.call(
               %Tesla.Env{
                 method: :get,
                 url: "http://127.0.0.1:#{port}",
                 body: nil,
                 headers: []
               },
               name: @finch_name,
               response: :stream,
               receive_timeout: 5_000
             )
  end

  test "raises on an unknown :response option" do
    assert_raise RuntimeError, ~r/Unknown response option: :bogus/, fn ->
      call(%Env{method: :get, url: "#{@http}/ip"}, response: :bogus)
    end
  end

  test "surfaces the protocol error hidden behind the Finch wrapper" do
    url = start_raw_server(fn socket -> :gen_tcp.send(socket, "NOT-HTTP garbage\r\n\r\n") end)

    assert {:error, %Mint.HTTPError{reason: :invalid_status_line}} =
             call(%Env{method: :get, url: url}, receive_timeout: 500)
  end

  describe "streamed response failures" do
    test "raises with the transport reason when the connection drops mid stream" do
      url = start_chunked_server(fn socket -> :gen_tcp.close(socket) end)

      assert {:ok, env} =
               call(%Env{method: :get, url: url}, response: :stream, receive_timeout: 200)

      assert_raise Tesla.Error, ~r/^:closed /, fn -> Enum.to_list(env.body) end
    end

    test "raises with :timeout when the next chunk takes longer than :receive_timeout" do
      url = start_chunked_server(fn _socket -> Process.sleep(1_000) end)

      assert {:ok, env} =
               call(%Env{method: :get, url: url}, response: :stream, receive_timeout: 200)

      assert_raise Tesla.Error, ~r/^:timeout /, fn -> Enum.to_list(env.body) end
    end

    test "ends the stream without raising when the response carries trailers" do
      url =
        start_chunked_server(fn socket ->
          :gen_tcp.send(socket, "0\r\nx-checksum: abc123\r\n\r\n")
        end)

      assert {:ok, env} =
               call(%Env{method: :get, url: url}, response: :stream, receive_timeout: 200)

      assert Enum.to_list(env.body) == ["hello"]
    end

    test "ends the stream without raising when the response completes" do
      url = start_chunked_server(fn socket -> :gen_tcp.send(socket, "0\r\n\r\n") end)

      assert {:ok, env} =
               call(%Env{method: :get, url: url}, response: :stream, receive_timeout: 200)

      assert Enum.to_list(env.body) == ["hello"]
    end
  end

  test "stops the request when the response stream is halted before its end" do
    test_pid = self()

    url =
      start_chunked_server(fn socket ->
        send(test_pid, {:chunked_server, self()})

        receive do
          :send_chunks -> :ok
        end

        for _ <- 1..50, do: :gen_tcp.send(socket, "5\r\nhello\r\n")
        send(test_pid, {:connection, :gen_tcp.recv(socket, 0, 2_000)})
      end)

    {:links, links} = Process.info(self(), :links)

    assert {:ok, env} =
             call(%Env{method: :get, url: url}, response: :stream, receive_timeout: 5_000)

    assert_receive {:chunked_server, server}, 1_000
    {:links, links_with_worker} = Process.info(self(), :links)
    assert [worker] = links_with_worker -- links

    :erlang.trace(worker, true, [:send, {:tracer, self()}])
    send(server, :send_chunks)

    assert_receive {:trace, ^worker, :send, {stream_ref, {:data, "hello"}}, ^test_pid}, 1_000

    for _ <- 1..2 do
      assert_receive {:trace, ^worker, :send, {^stream_ref, {:data, "hello"}}, ^test_pid},
                     1_000
    end

    :erlang.trace(worker, false, [:send])
    trace_ref = :erlang.trace_delivered(worker)
    assert_receive {:trace_delivered, ^worker, ^trace_ref}, 1_000
    flush_send_traces(worker)

    {:messages, messages} = Process.info(self(), :messages)
    assert Enum.count(messages, &match?({^stream_ref, {:data, "hello"}}, &1)) >= 3

    assert Enum.take(env.body, 2) == ["hello", "hello"]

    assert_receive {:connection, {:error, :closed}}, 1_000
    assert Process.info(self(), :messages) == {:messages, []}
    {:links, links_after} = Process.info(self(), :links)
    assert links_after -- links == []
  end

  defp flush_send_traces(worker) do
    receive do
      {:trace, ^worker, :send, _, _} -> flush_send_traces(worker)
    after
      0 -> :ok
    end
  end

  defp start_raw_server(respond) do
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

      respond.(socket)
      Process.sleep(500)
    end)

    "http://127.0.0.1:#{port}/"
  end

  # Sends a chunked response with a single "hello" chunk, then hands the socket
  # over to `after_chunk` to decide how the response ends.
  defp start_chunked_server(after_chunk) do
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
        "content-type: text/event-stream\r\n",
        "transfer-encoding: chunked\r\n\r\n",
        "5\r\nhello\r\n"
      ])

      after_chunk.(socket)
      # Keep the socket owner alive so the last bytes are not lost on exit.
      Process.sleep(500)
    end)

    "http://127.0.0.1:#{port}/"
  end
end
