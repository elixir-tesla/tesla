defmodule Tesla.Middleware.FollowRedirectsTest do
  use ExUnit.Case

  defmodule Client do
    use Tesla

    plug Tesla.Middleware.FollowRedirects

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "http://example.com/0" ->
            assert env.query == []
            {200, [{"content-type", "text/plain"}], "foo bar"}

          "http://example.com/" <> n ->
            next = String.to_integer(n) - 1
            {301, [{"location", "http://example.com/#{next}"}], ""}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  test "redirects if default max redirects isn't exceeded" do
    assert {:ok, env} = Client.get("http://example.com/5")
    assert env.status == 200
  end

  test "raise error when redirect default max redirects is exceeded" do
    assert {:error, {Tesla.Middleware.FollowRedirects, :too_many_redirects}} ==
             Client.get("http://example.com/6")
  end

  test "drop the query" do
    assert {:ok, env} = Client.get("http://example.com/5", some_query: "params")
    assert env.query == []
  end

  defmodule CustomMaxRedirectsClient do
    use Tesla

    plug Tesla.Middleware.FollowRedirects, max_redirects: 1

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "http://example.com/0" ->
            assert env.query == []
            {200, [{"content-type", "text/plain"}], "foo bar"}

          "http://example.com/" <> n ->
            next = String.to_integer(n) - 1
            {301, [{"location", "http://example.com/#{next}"}], ""}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  alias CustomMaxRedirectsClient, as: CMRClient

  test "redirects if custom max redirects isn't exceeded" do
    assert {:ok, env} = CMRClient.get("http://example.com/1")
    assert env.status == 200
  end

  test "raise error when custom max redirects is exceeded" do
    assert {:error, {Tesla.Middleware.FollowRedirects, :too_many_redirects}} ==
             CMRClient.get("http://example.com/2")
  end

  defmodule RelativeLocationClient do
    use Tesla

    plug Tesla.Middleware.FollowRedirects

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "https://example.com/pl" ->
            {200, [{"content-type", "text/plain"}], "foo bar"}

          "http://example.com" ->
            {301, [{"location", "https://example.com"}], ""}

          "https://example.com" ->
            {301, [{"location", "/pl"}], ""}

          "https://example.com/" ->
            {301, [{"location", "/pl"}], ""}

          "https://example.com/article" ->
            {301, [{"location", "/pl"}], ""}

          "https://example.com/one/two" ->
            {301, [{"location", "three"}], ""}

          "https://example.com/one/three" ->
            {200, [{"content-type", "text/plain"}], "foo bar baz"}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  alias RelativeLocationClient, as: RLClient

  test "supports relative address in location header" do
    assert {:ok, env} = RLClient.get("http://example.com")
    assert env.status == 200
  end

  test "doesn't create double slashes inside new url" do
    assert {:ok, env} = RLClient.get("https://example.com/")
    assert env.url == "https://example.com/pl"
  end

  test "rewrites URLs to their root" do
    assert {:ok, env} = RLClient.get("https://example.com/article")
    assert env.url == "https://example.com/pl"
  end

  test "rewrites URLs relative to the original URL" do
    assert {:ok, env} = RLClient.get("https://example.com/one/two")
    assert env.url == "https://example.com/one/three"
  end

  defmodule CustomRewriteMethodClient do
    use Tesla

    plug Tesla.Middleware.FollowRedirects

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "http://example.com/0" ->
            {200, [{"content-type", "text/plain"}], "foo bar"}

          "http://example.com/" <> n ->
            next = String.to_integer(n) - 1
            {303, [{"location", "http://example.com/#{next}"}], ""}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  alias CustomRewriteMethodClient, as: CRMClient

  test "rewrites method to get for 303 requests" do
    assert {:ok, env} = CRMClient.post("http://example.com/1", "")
    assert env.method == :get
  end

  test "drops the body and keeps HEAD for 303 requests" do
    adapter = fn
      %{url: "http://example.com/see-other"} = env ->
        {:ok, %{env | status: 303, headers: [{"location", "http://example.com/next"}], body: ""}}

      %{url: "http://example.com/next"} = env ->
        send(self(), {env.method, env.body})
        {:ok, %{env | status: 200, headers: [], body: "ok"}}
    end

    client = Tesla.client([Tesla.Middleware.FollowRedirects], adapter)

    assert {:ok, _env} = Tesla.post(client, "http://example.com/see-other", "body")
    assert_receive {:get, nil}

    assert {:ok, _env} = Tesla.put(client, "http://example.com/see-other", "body")
    assert_receive {:get, nil}

    assert {:ok, _env} = Tesla.head(client, "http://example.com/see-other")
    assert_receive {:head, nil}
  end

  defmodule CustomPreservesRequestClient do
    use Tesla

    plug Tesla.Middleware.FollowRedirects

    adapter fn env ->
      {status, headers, body} =
        case env.url do
          "http://example.com/0" ->
            {200, env.headers, env.body}

          "http://example.com/" <> n ->
            next = String.to_integer(n) - 1
            {307, [{"location", "http://example.com/#{next}"}], ""}
        end

      {:ok, %{env | status: status, headers: headers, body: body}}
    end
  end

  alias CustomPreservesRequestClient, as: CPRClient

  test "Preserves original request for 307" do
    assert {:ok, env} =
             CPRClient.post(
               "http://example.com/1",
               "Body data",
               headers: [{"X-Custom-Header", "custom value"}]
             )

    assert env.method == :post
    assert env.body == "Body data"
    assert env.headers == [{"X-Custom-Header", "custom value"}]
  end

  test "drops the original query on a 307 redirect" do
    assert {:ok, env} =
             CPRClient.post("http://example.com/1", "Body data", query: [token: "secret"])

    assert env.query == []
  end

  describe "headers" do
    defp setup_client(_) do
      middleware = [Tesla.Middleware.FollowRedirects]

      adapter = fn
        %{url: "http://example.com/keep", headers: headers} = env ->
          send(self(), headers)

          {:ok,
           %{env | status: 301, headers: [{"location", "http://example.com/next"}], body: ""}}

        %{url: "http://example.com/drop", headers: headers} = env ->
          send(self(), headers)

          {:ok,
           %{env | status: 301, headers: [{"location", "http://example.net/next"}], body: ""}}

        %{url: "http://example.com/see-other-same", headers: headers} = env ->
          send(self(), headers)

          {:ok,
           %{env | status: 303, headers: [{"location", "http://example.com/next"}], body: ""}}

        %{url: "http://example.com/next", headers: headers} = env ->
          send(self(), headers)
          {:ok, %{env | status: 200, headers: [], body: "ok com"}}

        %{url: "http://example.net/next", headers: headers} = env ->
          send(self(), headers)
          {:ok, %{env | status: 200, headers: [], body: "ok net"}}
      end

      {:ok, client: Tesla.client(middleware, adapter)}
    end

    setup :setup_client

    test "Keep authorization header on redirect to the same domain", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "",
                 headers: [
                   {"content-type", "text/plain"},
                   {"authorization", "Basic Zm9vOmJhcg=="}
                 ]
               )

      # Initial request receives all headers
      assert_receive [
        {"content-type", "text/plain"},
        {"authorization", "Basic Zm9vOmJhcg=="}
      ]

      # Next request also receives all headers
      assert_receive [
        {"content-type", "text/plain"},
        {"authorization", "Basic Zm9vOmJhcg=="}
      ]
    end

    test "Strip authorization header on redirect to a different domain", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"content-type", "text/plain"},
                   {"authorization", "Basic Zm9vOmJhcg=="}
                 ]
               )

      # Initial request receives all headers
      assert_receive [
        {"content-type", "text/plain"},
        {"authorization", "Basic Zm9vOmJhcg=="}
      ]

      # Next request does not receive authorization header
      assert_receive [
        {"content-type", "text/plain"}
      ]
    end

    test "Keep custom host header on redirect to a different domain", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "",
                 headers: [
                   {"host", "example.xyz"}
                 ]
               )

      # Initial request receives host header
      assert_receive [
        {"host", "example.xyz"}
      ]

      # Next request does not receive host header
      assert_receive [
        {"host", "example.xyz"}
      ]
    end

    test "Strip custom host header on redirect to a different domain", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"host", "example.xyz"}
                 ]
               )

      # Initial request receives host header
      assert_receive [
        {"host", "example.xyz"}
      ]

      # Next request does not receive host header
      assert_receive []
    end

    test "Strip Authorization header (canonical casing) on redirect to a different domain", %{
      client: client
    } do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"content-type", "text/plain"},
                   {"Authorization", "Basic Zm9vOmJhcg=="}
                 ]
               )

      assert_receive [
        {"content-type", "text/plain"},
        {"Authorization", "Basic Zm9vOmJhcg=="}
      ]

      assert_receive [
        {"content-type", "text/plain"}
      ]
    end

    test "Strip authorization header given as an atom key on cross-origin redirect", %{
      client: client
    } do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"content-type", "text/plain"},
                   {:Authorization, "Basic Zm9vOmJhcg=="}
                 ]
               )

      assert_receive [
        {"content-type", "text/plain"},
        {:Authorization, "Basic Zm9vOmJhcg=="}
      ]

      assert_receive [
        {"content-type", "text/plain"}
      ]
    end

    test "Strip Host header (canonical casing) on redirect to a different domain", %{
      client: client
    } do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"Host", "example.xyz"}
                 ]
               )

      assert_receive [
        {"Host", "example.xyz"}
      ]

      assert_receive []
    end

    test "Strip resource- and origin-specific headers on cross-origin redirect", %{
      client: client
    } do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/drop", "",
                 headers: [
                   {"Authorization", "Bearer token"},
                   {"Cookie", "session=abc"},
                   {"Proxy-Authorization", "Basic xyz"},
                   {"Referer", "http://example.com/start"},
                   {"Origin", "http://example.com"},
                   {"x-custom", "keep"}
                 ]
               )

      assert_receive [
        {"Authorization", "Bearer token"},
        {"Cookie", "session=abc"},
        {"Proxy-Authorization", "Basic xyz"},
        {"Referer", "http://example.com/start"},
        {"Origin", "http://example.com"},
        {"x-custom", "keep"}
      ]

      assert_receive [{"x-custom", "keep"}]
    end

    test "Keep resource-specific headers on same-origin redirect", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "",
                 headers: [
                   {"Cookie", "session=abc"},
                   {"Referer", "http://example.com/start"}
                 ]
               )

      assert_receive [
        {"Cookie", "session=abc"},
        {"Referer", "http://example.com/start"}
      ]

      assert_receive [
        {"Cookie", "session=abc"},
        {"Referer", "http://example.com/start"}
      ]
    end

    test "Strip hop-by-hop headers on any redirect", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "",
                 headers: [
                   {"Connection", "close"},
                   {"Keep-Alive", "timeout=5"},
                   {"TE", "trailers"},
                   {"x-custom", "keep"}
                 ]
               )

      assert_receive [
        {"Connection", "close"},
        {"Keep-Alive", "timeout=5"},
        {"TE", "trailers"},
        {"x-custom", "keep"}
      ]

      assert_receive [{"x-custom", "keep"}]
    end

    test "Strip cache validator headers on any redirect", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "",
                 headers: [
                   {"If-None-Match", "\"etag\""},
                   {"If-Modified-Since", "Tue, 01 Jan 2030 00:00:00 GMT"},
                   {"If-Match", "\"etag\""},
                   {"If-Unmodified-Since", "Tue, 01 Jan 2030 00:00:00 GMT"},
                   {"If-Range", "\"etag\""},
                   {"x-custom", "keep"}
                 ]
               )

      assert_receive [
        {"If-None-Match", "\"etag\""},
        {"If-Modified-Since", "Tue, 01 Jan 2030 00:00:00 GMT"},
        {"If-Match", "\"etag\""},
        {"If-Unmodified-Since", "Tue, 01 Jan 2030 00:00:00 GMT"},
        {"If-Range", "\"etag\""},
        {"x-custom", "keep"}
      ]

      assert_receive [{"x-custom", "keep"}]
    end

    test "Strip representation metadata when 303 changes method to GET", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/see-other-same", "body",
                 headers: [
                   {"Content-Type", "application/json"},
                   {"Content-Length", "4"},
                   {"Content-Encoding", "gzip"},
                   {"Content-Language", "en"},
                   {"Content-Location", "/orig"},
                   {"Digest", "sha-256=abc"},
                   {"Last-Modified", "Tue, 01 Jan 2030 00:00:00 GMT"},
                   {"x-custom", "keep"}
                 ]
               )

      assert_receive [
        {"Content-Type", "application/json"},
        {"Content-Length", "4"},
        {"Content-Encoding", "gzip"},
        {"Content-Language", "en"},
        {"Content-Location", "/orig"},
        {"Digest", "sha-256=abc"},
        {"Last-Modified", "Tue, 01 Jan 2030 00:00:00 GMT"},
        {"x-custom", "keep"}
      ]

      assert_receive [{"x-custom", "keep"}]
    end

    test "Keep representation metadata when method is preserved (301)", %{client: client} do
      assert {:ok, _env} =
               Tesla.post(client, "http://example.com/keep", "body",
                 headers: [
                   {"Content-Type", "application/json"}
                 ]
               )

      assert_receive [{"Content-Type", "application/json"}]
      assert_receive [{"Content-Type", "application/json"}]
    end
  end

  describe "responses that are not followed" do
    defmodule NoRedirectsErrorClient do
      use Tesla

      plug Tesla.Middleware.FollowRedirects, max_redirects: 0

      adapter fn _env -> {:error, :econnrefused} end
    end

    defmodule MissingLocationClient do
      use Tesla

      plug Tesla.Middleware.FollowRedirects

      adapter fn env -> {:ok, %{env | status: 301, headers: [], body: "no location"}} end
    end

    test "passes an adapter error through untouched when no redirects are left" do
      assert {:error, :econnrefused} = NoRedirectsErrorClient.get("http://example.com/")
    end

    test "returns the response when a redirect has no location header" do
      assert {:ok, env} = MissingLocationClient.get("http://example.com/")
      assert env.status == 301
      assert env.body == "no location"
    end
  end
end
