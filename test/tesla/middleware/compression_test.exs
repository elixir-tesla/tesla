defmodule Tesla.Middleware.CompressionTest do
  use ExUnit.Case

  defmodule CompressionGzipRequestClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}], :zlib.gunzip(env.body)}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "compress request body (gzip)" do
    assert {:ok, env} = CompressionGzipRequestClient.post("/", "compress request")
    assert env.body == "compress request"
  end

  defmodule CompressionDeflateRequestClient do
    use Tesla

    plug Tesla.Middleware.Compression, format: "deflate", max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}], :zlib.unzip(env.body)}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "compress request body (deflate)" do
    assert {:ok, env} = CompressionDeflateRequestClient.post("/", "compress request")
    assert env.body == "compress request"
  end

  defmodule CompressionResponseClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/response-gzip" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}],
             :zlib.gzip("decompressed gzip")}

          "/response-deflate" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "deflate"}],
             :zlib.zip("decompressed deflate")}

          "/response-zlib-deflate" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "deflate"}],
             :zlib.compress("decompressed zlib deflate")}

          "/single-known-with-unknown" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "zstd, gzip"}],
             :zlib.gzip("decompressed gzip")}

          "/response-identity" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "identity"}], "unchanged"}

          "/response-empty" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}], ""}

          "/response-with-content-length" ->
            body = :zlib.gzip("decompressed gzip")

            {200,
             [
               {"content-type", "text/plain"},
               {"content-encoding", "gzip"},
               {"content-length", "#{byte_size(body)}"}
             ], body}

          "/response-empty-with-content-length" ->
            {200,
             [
               {"content-type", "text/plain"},
               {"content-encoding", "gzip"},
               {"content-length", "4194304"}
             ], ""}

          "/stacked-gzip" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip, gzip"}],
             :zlib.gzip(:zlib.gzip("inner"))}

          "/stacked-mixed" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip, deflate"}],
             "irrelevant - never reached"}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "decompress response body (gzip)" do
    assert {:ok, env} = CompressionResponseClient.get("/response-gzip")
    assert env.headers == [{"content-type", "text/plain"}]
    assert env.body == "decompressed gzip"
  end

  test "decompress response body (deflate)" do
    assert {:ok, env} = CompressionResponseClient.get("/response-deflate")
    assert env.body == "decompressed deflate"
  end

  test "decompress response body (deflate in the zlib format)" do
    assert {:ok, env} = CompressionResponseClient.get("/response-zlib-deflate")
    assert env.body == "decompressed zlib deflate"
  end

  test "rejects a bad zlib checksum even when the bytes also form raw deflate" do
    payload =
      :binary.copy(<<0>>, 154) <> <<1, 0, 0, 255, 255>> <> :binary.copy(<<0>>, 65_220)

    wrapped =
      <<0x78, 0x9C, 0, 0x63, 0xFF, 0x9C, 0>> <>
        payload <>
        <<1, 0, 0, 255, 255>> <> <<:erlang.adler32(payload)::32>>

    assert :zlib.uncompress(wrapped) == payload
    assert byte_size(:zlib.unzip(wrapped)) == 156

    env = %Tesla.Env{headers: [{"content-encoding", "deflate"}], body: wrapped}
    assert Tesla.Middleware.Compression.decompress(env, max_body_size: 100_000).body == payload

    corrupted =
      binary_part(wrapped, 0, byte_size(wrapped) - 1) <>
        <<Bitwise.bxor(:binary.last(wrapped), 1)>>

    assert byte_size(:zlib.unzip(corrupted)) == 156

    error =
      assert_raise Tesla.Middleware.Compression.Error, fn ->
        Tesla.Middleware.Compression.decompress(%{env | body: corrupted},
          max_body_size: 100_000
        )
      end

    assert error.reason == {:zlib, :data_error}
  end

  test "enforces the size limit for zlib-framed deflate responses" do
    env = %Tesla.Env{
      headers: [{"content-encoding", "deflate"}],
      body: :zlib.compress(String.duplicate("a", 100_000))
    }

    error =
      assert_raise Tesla.Middleware.Compression.Error, fn ->
        Tesla.Middleware.Compression.decompress(env, max_body_size: 1_000)
      end

    assert error.reason == :max_body_size_exceeded
  end

  test "decompresses deflate responses of every compression level in either format" do
    body = String.duplicate("decompressed deflate ", 2_000)

    for level <- 0..9, window_bits <- [15, 9, -15] do
      z = :zlib.open()
      :ok = :zlib.deflateInit(z, level, :deflated, window_bits, 8, :default)
      compressed = IO.iodata_to_binary(:zlib.deflate(z, body, :finish))
      :zlib.close(z)

      env = %Tesla.Env{headers: [{"content-encoding", "deflate"}], body: compressed}

      assert Tesla.Middleware.Compression.decompress(env, max_body_size: 100_000).body == body
    end
  end

  test "raises on a deflate response that asks for a preset dictionary" do
    env = %Tesla.Env{headers: [{"content-encoding", "deflate"}], body: <<0x78, 0xBB, 0, 0, 0, 1>>}

    assert_raise Tesla.Middleware.Compression.Error, ~r/data_error/, fn ->
      Tesla.Middleware.Compression.decompress(env, max_body_size: 100)
    end
  end

  test "rejects raw deflate with a zlib header that asks for a preset dictionary" do
    payload = :binary.copy("A", 187)
    raw = <<0x78, 0xBB, 0, 0x44, 0xFF>> <> payload <> <<1, 0, 0, 0xFF, 0xFF>>

    assert rem(0x78BB, 31) == 0
    assert Bitwise.band(0xBB, 0x20) == 0x20
    assert :zlib.unzip(raw) == payload

    env = %Tesla.Env{headers: [{"content-encoding", "deflate"}], body: raw}

    error =
      assert_raise Tesla.Middleware.Compression.Error, fn ->
        Tesla.Middleware.Compression.decompress(env, max_body_size: 1_000)
      end

    assert error.reason == {:zlib, :need_dictionary}
  end

  test "rejects incomplete short deflate bodies with a decompression error" do
    for body <- [<<>>, <<0>>] do
      env = %Tesla.Env{headers: [{"content-encoding", "deflate"}], body: body}

      error =
        assert_raise Tesla.Middleware.Compression.Error, fn ->
          Tesla.Middleware.Compression.decompress(env, max_body_size: 100)
        end

      assert error.reason == {:zlib, :data_error}
    end
  end

  test "stops decompressing on first unsupported content-encoding" do
    assert {:ok, env} = CompressionResponseClient.get("/single-known-with-unknown")
    assert env.body == "decompressed gzip"
    assert env.headers == [{"content-type", "text/plain"}, {"content-encoding", "zstd"}]
  end

  test "return unchanged response for unsupported content-encoding" do
    assert {:ok, env} = CompressionResponseClient.get("/response-identity")
    assert env.body == "unchanged"
    assert env.headers == [{"content-type", "text/plain"}]
  end

  test "raises on invalid empty-body response (gzip)" do
    assert_raise Tesla.Middleware.Compression.Error, fn ->
      CompressionResponseClient.get("/response-empty")
    end
  end

  describe "zlib error contract" do
    # The middleware catches :data_error as a bare atom. These pin that shape so a
    # future OTP raising something else fails here instead of escaping the middleware.
    test "empty gzip stream raises the bare atom" do
      assert catch_zlib_error("", 47) == :data_error
    end

    test "garbage gzip stream raises the bare atom" do
      assert catch_zlib_error("not gzip at all", 47) == :data_error
    end

    test "truncated gzip stream raises the bare atom" do
      complete = :zlib.gzip("some body worth truncating")

      assert catch_zlib_error(binary_part(complete, 0, byte_size(complete) - 5), 47) ==
               :data_error
    end

    test "empty deflate stream raises the bare atom" do
      assert catch_zlib_error("", 15) == :data_error
    end

    test "garbage deflate stream raises the bare atom" do
      assert catch_zlib_error("not deflate at all", 15) == :data_error
    end
  end

  test "surfaces the zlib reason on an undecompressable response" do
    error =
      assert_raise Tesla.Middleware.Compression.Error, fn ->
        CompressionResponseClient.get("/response-empty")
      end

    assert error.reason == {:zlib, :data_error}
  end

  defp catch_zlib_error(body, window_bits) do
    z = :zlib.open()

    try do
      :zlib.inflateInit(z, window_bits)
      _ = :zlib.safeInflate(z, body)
      :zlib.inflateEnd(z)
      :no_error
    catch
      :error, reason -> reason
    after
      :zlib.close(z)
    end
  end

  test "updates existing content-length header" do
    expected_body = "decompressed gzip"
    assert {:ok, env} = CompressionResponseClient.get("/response-with-content-length")
    assert env.body == expected_body

    assert env.headers == [
             {"content-type", "text/plain"},
             {"content-length", "#{byte_size(expected_body)}"}
           ]
  end

  test "preserves compression headers for HEAD requests" do
    assert {:ok, env} = CompressionResponseClient.head("/response-empty-with-content-length")
    assert env.body == ""

    assert env.headers == [
             {"content-type", "text/plain"},
             {"content-encoding", "gzip"},
             {"content-length", "4194304"}
           ]
  end

  test "rejects responses advertising stacked gzip codecs (zip-bomb pattern)" do
    assert_raise Tesla.Middleware.Compression.Error, ~r/more than one supported/, fn ->
      CompressionResponseClient.get("/stacked-gzip")
    end
  end

  test "rejects responses advertising mixed stacked codecs" do
    assert_raise Tesla.Middleware.Compression.Error, ~r/more than one supported/, fn ->
      CompressionResponseClient.get("/stacked-mixed")
    end
  end

  defmodule BombClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 1024

    adapter fn env ->
      case env.url do
        "/bomb" ->
          body = :zlib.gzip(:binary.copy(<<0>>, 4 * 1024 * 1024))

          {:ok,
           %{
             env
             | status: 200,
               headers: [
                 {"content-type", "application/octet-stream"},
                 {"content-encoding", "gzip"}
               ],
               body: body
           }}
      end
    end
  end

  test "aborts decompression when output exceeds :max_body_size" do
    assert_raise Tesla.Middleware.Compression.Error, ~r/max_body_size/, fn ->
      BombClient.get("/bomb")
    end
  end

  defmodule MissingLimitClient do
    use Tesla

    plug Tesla.Middleware.Compression

    adapter fn env ->
      {:ok,
       %{
         env
         | status: 200,
           headers: [{"content-type", "text/plain"}, {"content-encoding", "gzip"}],
           body: :zlib.gzip("hello")
       }}
    end
  end

  test "requires :max_body_size to be set" do
    assert_raise ArgumentError, ~r/:max_body_size/, fn ->
      MissingLimitClient.get("/")
    end
  end

  defmodule InfinityLimitClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: :infinity

    adapter fn env ->
      {:ok,
       %{
         env
         | status: 200,
           headers: [{"content-type", "text/plain"}, {"content-encoding", "gzip"}],
           body: :zlib.gzip("hello")
       }}
    end
  end

  test "accepts :infinity as an explicit opt-out of the cap" do
    assert {:ok, env} = InfinityLimitClient.get("/")
    assert env.body == "hello"
  end

  defmodule CompressRequestDecompressResponseClient do
    use Tesla

    plug Tesla.Middleware.CompressRequest
    plug Tesla.Middleware.DecompressResponse, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}], env.body}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "CompressRequest / DecompressResponse work without options" do
    alias CompressRequestDecompressResponseClient, as: CRDRClient
    assert {:ok, env} = CRDRClient.post("/", "foo bar")
    assert env.body == "foo bar"
  end

  defmodule CompressionHeadersClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}],
             TestSupport.gzip_headers(env)}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "Compression headers" do
    assert {:ok, env} = CompressionHeadersClient.get("/")
    assert env.body == "accept-encoding: gzip, deflate, identity"
  end

  defmodule DecompressResponseHeadersClient do
    use Tesla

    plug Tesla.Middleware.DecompressResponse, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}],
             TestSupport.gzip_headers(env)}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "Decompress response headers" do
    assert {:ok, env} = DecompressResponseHeadersClient.get("/")
    assert env.body == "accept-encoding: gzip, deflate, identity"
  end

  defmodule CompressRequestHeadersClient do
    use Tesla

    plug Tesla.Middleware.CompressRequest

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "/" ->
            {200, [{"content-type", "text/plain"}, {"content-encoding", "gzip"}], env.headers}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "Compress request headers" do
    assert {:ok, env} = CompressRequestHeadersClient.get("/")
    assert env.body == []
  end

  defmodule FailingAdapterClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn _env -> {:error, :econnrefused} end
  end

  test "passes an adapter error through untouched" do
    assert {:error, :econnrefused} = FailingAdapterClient.get("/")
  end

  defmodule NoBodyClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {:ok, %{env | status: 204, headers: [{"content-length", "0"}], body: nil}}
    end
  end

  test "leaves the content-length alone when there is no body to measure" do
    assert {:ok, env} = NoBodyClient.get("/")
    assert env.body == nil
    assert env.headers == [{"content-length", "0"}]
  end

  defmodule InvalidLimitClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: "32 megabytes"

    adapter fn env -> {:ok, %{env | status: 200, headers: [], body: ""}} end
  end

  test "rejects a :max_body_size that is neither a positive integer nor :infinity" do
    assert_raise ArgumentError, ~r/must be a positive integer or :infinity/, fn ->
      InvalidLimitClient.get("/")
    end
  end

  defmodule ZeroLimitClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 0

    adapter fn env -> {:ok, %{env | status: 200, headers: [], body: ""}} end
  end

  test "rejects a :max_body_size of zero" do
    assert_raise ArgumentError, ~r/must be a positive integer or :infinity/, fn ->
      ZeroLimitClient.get("/")
    end
  end

  # `:zlib.safeInflate/2` hands back at most 16 KiB per call, so a body that
  # inflates past that is the only way to exercise more than one inflate step.
  @multi_chunk_body String.duplicate("multi chunk body ", 6_000)

  defmodule MultiChunkClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 32 * 1024 * 1024

    adapter fn env ->
      {:ok, %{env | status: 200, headers: [{"content-encoding", "gzip"}], body: env.body}}
    end
  end

  test "inflates a body that spans several inflate steps" do
    assert byte_size(@multi_chunk_body) > 16 * 1024
    assert {:ok, env} = MultiChunkClient.post("/", @multi_chunk_body)
    assert env.body == @multi_chunk_body
  end

  defmodule LateBombClient do
    use Tesla

    plug Tesla.Middleware.Compression, max_body_size: 20 * 1024

    adapter fn env ->
      {:ok, %{env | status: 200, headers: [{"content-encoding", "gzip"}], body: env.body}}
    end
  end

  test "aborts once a later inflate step pushes the body past :max_body_size" do
    assert_raise Tesla.Middleware.Compression.Error, ~r/max_body_size/, fn ->
      LateBombClient.post("/", @multi_chunk_body)
    end
  end

  describe "gzip responses with several members" do
    defp gunzip(body, max_body_size \\ 1_000_000) do
      env = %Tesla.Env{headers: [{"content-encoding", "gzip"}], body: body}
      Tesla.Middleware.Compression.decompress(env, max_body_size: max_body_size).body
    end

    defp assert_gzip_data_error(body) do
      error =
        assert_raise Tesla.Middleware.Compression.Error, fn ->
          gunzip(body)
        end

      assert error.reason == {:zlib, :data_error}
    end

    test "returns the contents of every member" do
      assert gunzip(:zlib.gzip("first ") <> :zlib.gzip("second")) == "first second"
      assert gunzip(:zlib.gzip("first ") <> :zlib.gzip("") <> :zlib.gzip("last")) == "first last"

      large = String.duplicate("large member ", 10_000)
      assert gunzip(:zlib.gzip(large) <> :zlib.gzip(large)) == large <> large
    end

    test "applies :max_body_size to all members together" do
      member = :zlib.gzip(String.duplicate("a", 600))

      assert gunzip(member <> member, 1_200) == String.duplicate("a", 1_200)

      assert_raise Tesla.Middleware.Compression.Error, ~r/max_body_size/, fn ->
        gunzip(member <> member, 1_000)
      end
    end

    test "rejects a later member with a bad checksum" do
      second = :zlib.gzip("second")
      checksum_offset = byte_size(second) - 8
      <<prefix::binary-size(checksum_offset), checksum_byte, suffix::binary>> = second
      corrupted_second = prefix <> <<Bitwise.bxor(checksum_byte, 1)>> <> suffix

      assert_gzip_data_error(:zlib.gzip("first") <> corrupted_second)
    end

    test "rejects a truncated later member" do
      second = :zlib.gzip("second")
      truncated_second = binary_part(second, 0, byte_size(second) - 1)

      assert_gzip_data_error(:zlib.gzip("first") <> truncated_second)
    end

    test "rejects trailing data that is not a member" do
      assert_gzip_data_error(:zlib.gzip("body") <> "garbage")
      assert_gzip_data_error(:zlib.gzip("body") <> <<0, 0, 0, 0>>)
    end
  end
end
