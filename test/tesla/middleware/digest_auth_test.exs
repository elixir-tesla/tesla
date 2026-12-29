defmodule Tesla.Middleware.DigestAuthTest do
  use ExUnit.Case, async: false

  defmodule DigestClient do
    use Tesla

    adapter fn env ->
      if env.url == "/framing-protected" and env.method == :get do
        send(self(), {:digest_preflight, env})
      end

      {:ok,
       cond do
         env.url == "/no-digest-auth" ->
           env

         Tesla.get_header(env, "authorization") ->
           env

         env.url == "/no-opaque" ->
           Tesla.put_headers(env, [
             {"www-authenticate",
              ~s(Digest realm="testrealm@host.com", qop="auth", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093")}
           ])

         env.url == "/empty-opaque" ->
           Tesla.put_headers(env, [
             {"www-authenticate",
              ~S(Digest realm="testrealm@host.com", qop="auth", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="")}
           ])

         env.url == "/escaped-opaque" ->
           Tesla.put_headers(env, [
             {"www-authenticate",
              ~S(Digest realm="testrealm@host.com", qop="auth", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="a\"b")}
           ])

         env.url == "/query-protected" and
             Tesla.build_url(env) != "/query-protected?page=2&scope=default" ->
           env

         env.url == "/tenant-protected" and Tesla.get_header(env, "x-tenant") != "acme" ->
           env

         true ->
           Tesla.put_headers(env, [
             {"www-authenticate",
              """
              Digest realm="testrealm@host.com",
              qop="auth,auth-int",
              nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093",
              opaque="5ccc069c403ebaf9f0171e9517f40e41"
              """}
           ])
       end}
    end

    def client(username, password, opts \\ %{}, middleware \\ []) do
      Tesla.client(
        middleware ++
          [
            {
              Tesla.Middleware.DigestAuth,
              Map.merge(
                %{
                  username: username,
                  password: password,
                  cnonce_fn: fn -> "0a4f113b" end,
                  nc: "00000001"
                },
                opts
              )
            }
          ]
      )
    end
  end

  defmodule DigestClientWithDefaults do
    use Tesla

    def client do
      Tesla.client([
        {Tesla.Middleware.DigestAuth, nil}
      ])
    end
  end

  defmodule DigestHttpClient do
    use Tesla

    adapter Tesla.Adapter.Httpc
  end

  test "sends request with proper authorization header" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("/dir/index.html")

    auth_header = Tesla.get_header(request, "authorization")

    assert auth_header =~ ~r/^Digest /
    assert auth_header =~ "username=\"Mufasa\""
    assert auth_header =~ "realm=\"testrealm@host.com\""
    assert auth_header =~ "algorithm=MD5"
    assert auth_header =~ "qop=auth"
    assert auth_header =~ "uri=\"/dir/index.html\""
    assert auth_header =~ "nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\""
    assert auth_header =~ "nc=00000001"
    assert auth_header =~ "cnonce=\"0a4f113b\""
    assert auth_header =~ "response=\"6629fae49393a05397450978507c4ef1\""
  end

  test "sends back the opaque value from the challenge" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("/dir/index.html")

    auth_header = Tesla.get_header(request, "authorization")

    assert auth_header =~ "opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""
  end

  test "leaves out opaque when the challenge has none" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("/no-opaque")

    auth_header = Tesla.get_header(request, "authorization")

    assert auth_header =~ "nonce=\"dcd98b7102dd2f0e8b11d0f600bfb0c093\""
    refute auth_header =~ "opaque="
  end

  test "echoes an empty opaque value from the challenge" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("/empty-opaque")

    assert Tesla.get_header(request, "authorization") =~ ~S(opaque="")
  end

  test "echoes an opaque value with an escaped quote" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("/escaped-opaque")

    assert Tesla.get_header(request, "authorization") =~ ~S(opaque="a\"b")
  end

  test "includes the query string in uri and response" do
    for {url, opts} <- [{"/dir/index.html", [query: [page: 2]]}, {"/dir/index.html?page=2", []}] do
      assert {:ok, request} =
               DigestClient.client("Mufasa", "Circle Of Life")
               |> DigestClient.get(url, opts)

      auth_header = Tesla.get_header(request, "authorization")

      assert auth_header =~ "uri=\"/dir/index.html?page=2\""
      assert auth_header =~ "response=\"9b6f41a431175cf34dc0de02bd94e935\""
    end
  end

  test "uses the complete query for the challenge without repeating query defaults" do
    client =
      DigestClient.client(
        "Mufasa",
        "Circle Of Life",
        %{},
        [{Tesla.Middleware.Query, [scope: "default"]}]
      )

    assert {:ok, request} = DigestClient.get(client, "/query-protected", query: [page: 2])
    assert Tesla.build_url(request) == "/query-protected?page=2&scope=default"
    assert auth_header = Tesla.get_header(request, "authorization")
    assert auth_header =~ ~S(uri="/query-protected?page=2&scope=default")
  end

  test "keeps upstream headers needed for the digest challenge" do
    client =
      DigestClient.client(
        "Mufasa",
        "Circle Of Life",
        %{},
        [{Tesla.Middleware.Headers, [{"x-tenant", "acme"}]}]
      )

    assert {:ok, request} = DigestClient.get(client, "/tenant-protected")
    assert Tesla.get_header(request, "authorization")
  end

  test "omits body framing headers from a no-body digest challenge" do
    for header <- [{"content-length", "7"}, {"transfer-encoding", "chunked"}] do
      assert {:ok, request} =
               DigestClient.client("Mufasa", "Circle Of Life")
               |> DigestClient.post("/framing-protected", "payload",
                 headers: [header],
                 opts: [pre_auth_method: :get]
               )

      assert Tesla.get_header(request, "authorization")
      assert_receive {:digest_preflight, preflight}
      assert preflight.method == :get
      assert preflight.body == nil
      refute Tesla.get_header(preflight, elem(header, 0))
    end
  end

  test "uses / as uri when the url has no path" do
    assert {:ok, request} =
             DigestClient.client("Mufasa", "Circle Of Life")
             |> DigestClient.get("http://example.com")

    auth_header = Tesla.get_header(request, "authorization")

    assert auth_header =~ "uri=\"/\""
    assert auth_header =~ "response=\"d44a9a5b1ac4e32c0587816674183be6\""
  end

  test "has default values for username and nc" do
    assert {:ok, response} = DigestClientWithDefaults.client() |> DigestClient.get("/")
    auth_header = Tesla.get_header(response, "authorization")

    assert auth_header =~ "username=\"\""
    assert auth_header =~ "nc=00000000"
  end

  test "generates different cnonce with each request by default" do
    assert {:ok, env} = DigestClientWithDefaults.client() |> DigestClient.get("/")
    [_, cnonce_1 | _] = Regex.run(~r/cnonce="(.*?)"/, Tesla.get_header(env, "authorization"))

    assert {:ok, env} = DigestClientWithDefaults.client() |> DigestClient.get("/")
    [_, cnonce_2 | _] = Regex.run(~r/cnonce="(.*?)"/, Tesla.get_header(env, "authorization"))

    assert cnonce_1 != cnonce_2
  end

  test "works when passing custom opts" do
    assert {:ok, request} =
             DigestClientWithDefaults.client() |> DigestClient.get("/", opts: [hodor: "hodor"])

    assert request.opts == [hodor: "hodor"]
  end

  test "ignores digest auth when server doesn't respond with www-authenticate header" do
    assert {:ok, response} =
             DigestClientWithDefaults.client() |> DigestClient.get("/no-digest-auth")

    refute Tesla.get_header(response, "authorization")
  end

  test "httpc accepts the RFC digest with an empty opaque challenge" do
    url = start_digest_server("", "", "/dir/index.html", "6629fae49393a05397450978507c4ef1")

    assert {:ok, %Tesla.Env{status: 200, body: "authorized"}} =
             DigestHttpClient.get(Tesla.client([digest_auth()]), url)
  end

  test "httpc accepts an escaped opaque challenge and a query target" do
    url =
      start_digest_server(
        ~S(a\"b),
        "a\"b",
        "/dir/index.html?page=2",
        "9b6f41a431175cf34dc0de02bd94e935"
      )

    assert {:ok, %Tesla.Env{status: 200, body: "authorized"}} =
             DigestHttpClient.get(Tesla.client([digest_auth()]), url, query: [page: 2])
  end

  test "httpc signs a query added after DigestAuth" do
    url =
      start_digest_server(
        "",
        "",
        "/dir/index.html?page=2",
        "9b6f41a431175cf34dc0de02bd94e935"
      )

    client = Tesla.client([digest_auth(), {Tesla.Middleware.Query, [page: 2]}])

    assert {:ok, %Tesla.Env{status: 200, body: "authorized"}} =
             DigestHttpClient.get(client, url)
  end

  describe "challenge selection" do
    @digest ~s(Digest realm="testrealm@host.com", qop="auth", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093")

    test "answers a Digest challenge sent after another header" do
      assert authorization([~s(Basic realm="basic"), @digest]) == authorization([@digest])
    end

    test "keeps the parameters of challenges sharing a header apart" do
      expected = authorization([@digest])

      assert authorization([~s(Basic realm="basic", #{@digest})]) == expected
      assert authorization([~s(#{@digest}, Basic realm="basic")]) == expected
      assert authorization(["Negotiate, " <> @digest]) == expected
    end

    test "treats scheme and parameter names as case-insensitive" do
      challenge =
        ~s(DIGEST Realm="testrealm@host.com", QOP="auth", Nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093")

      assert authorization([challenge]) == authorization([@digest])
    end

    test "prefers the MD5 challenge over algorithms it cannot compute" do
      sha256 = ~s(Digest realm="sha", nonce="sha-nonce", algorithm=SHA-256, qop="auth")

      assert authorization([sha256, @digest <> ", algorithm=MD5"]) == authorization([@digest])
      assert authorization([sha256]) =~ ~s(realm="sha")
    end

    test "sends no authorization when there is no Digest challenge to answer" do
      assert authorization([~s(Basic realm="basic")]) == nil
      assert authorization([~s(realm="no scheme")]) == nil
      assert authorization([~s(Digest realm="no nonce")]) == nil
      assert authorization([~s(Bearer error="use Digest", realm="r", nonce="n")]) == nil
    end

    defp authorization(challenges) do
      adapter = fn env ->
        headers = Enum.map(challenges, &{"www-authenticate", &1})
        {:ok, %{env | status: 401, headers: env.headers ++ headers}}
      end

      assert {:ok, env} = Tesla.get(Tesla.client([digest_auth()], adapter), "/dir/index.html")
      Tesla.get_header(env, "authorization")
    end
  end

  defp digest_auth do
    {Tesla.Middleware.DigestAuth,
     %{
       username: "Mufasa",
       password: "Circle Of Life",
       cnonce_fn: fn -> "0a4f113b" end,
       nc: "00000001"
     }}
  end

  defp start_digest_server(opaque_wire, opaque, target, response) do
    listener_ref = :"digest-auth-#{System.unique_integer([:positive])}"

    dispatch =
      :cowboy_router.compile([
        {:_,
         [
           {"/dir/index.html", Tesla.TestSupport.DigestAuthHandler,
            %{opaque_wire: opaque_wire, opaque: opaque, target: target, response: response}}
         ]}
      ])

    {:ok, _pid} =
      :cowboy.start_clear(listener_ref, [port: 0], %{env: %{dispatch: dispatch}})

    on_exit(fn -> :cowboy.stop_listener(listener_ref) end)

    {_, port} = :ranch.get_addr(listener_ref)
    "http://127.0.0.1:#{port}/dir/index.html"
  end
end
