defmodule Tesla.Middleware.DecodeRelsTest do
  use ExUnit.Case

  defmodule Client do
    use Tesla

    plug Tesla.Middleware.DecodeRels

    adapter fn env ->
      {:ok,
       case env.url do
         "/rels-with-semi-colon-in-quote" ->
           Tesla.put_headers(env, [
             {"link", ~s(<https://api.github.com/resource?page=2>; rel=next,
               <https://api.github.com/resource?page=5>; rel="some;back",
               <https://api.github.com/resource?page=5>; rel=last)}
           ])

         "/rels-with-no-quotes" ->
           Tesla.put_headers(env, [
             {"link", ~s(<https://api.github.com/resource?page=2>; rel=next,
               <https://api.github.com/resource?page=5>; rel=last)}
           ])

         "/rels" ->
           Tesla.put_headers(env, [
             {"link", ~s(<https://api.github.com/resource?page=2>; rel="next",
               <https://api.github.com/resource?page=5>; rel="last")}
           ])

         "/rels-in-several-headers" ->
           Tesla.put_headers(env, [
             {"link", ~s(<https://example.com/wp-json/>; rel="https://api.w.org/")},
             {"link", ~s(<https://example.com/posts?page=1>; rel="prev",
               <https://example.com/posts?page=3>; rel="next")}
           ])

         _ ->
           env
       end}
    end
  end

  test "decode rels from several link headers" do
    assert {:ok, env} = Client.get("/rels-in-several-headers")

    assert env.opts[:rels] == %{
             "https://api.w.org/" => "https://example.com/wp-json/",
             "prev" => "https://example.com/posts?page=1",
             "next" => "https://example.com/posts?page=3"
           }
  end

  test "recognizes Link field names regardless of case" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         Tesla.put_headers(env, [
           {"Link", ~s(<https://example.com/prev>; rel=prev)},
           {"lInK", ~s(<https://example.com/next>; rel=next)}
         ])}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")

    assert env.opts[:rels] == %{
             "prev" => "https://example.com/prev",
             "next" => "https://example.com/next"
           }
  end

  test "resolves relative targets against the request URL without its fragment" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok, Tesla.put_header(env, "link", ~s(<../next>; rel=next, <>; rel=self))}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/items/current?sort=asc#local")

    assert env.opts[:rels] == %{
             "next" => "https://example.com/next",
             "self" => "https://example.com/items/current?sort=asc"
           }
  end

  test "preserves repeated relations as ordered links" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link", ~s(</first>; rel=next)},
               {"link", ~s(</second>; rel=next)}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/page")
    assert [first, second] = env.opts[:links]
    assert first.__struct__ == Tesla.Middleware.DecodeRels.Link
    assert second.__struct__ == Tesla.Middleware.DecodeRels.Link

    assert {Map.take(first, [:rel, :target, :context]),
            Map.take(second, [:rel, :target, :context])} ==
             {
               %{
                 rel: "next",
                 target: "https://example.com/first",
                 context: "https://example.com/page"
               },
               %{
                 rel: "next",
                 target: "https://example.com/second",
                 context: "https://example.com/page"
               }
             }

    assert env.opts[:rels] == %{"next" => "https://example.com/second"}
  end

  test "emits one link for each relation type in a rel parameter" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok, %{env | status: 200, headers: [{"link", ~s(<../next>; rel="next prev")}]}}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/pages/current")

    assert Enum.map(env.opts[:links], &{&1.rel, &1.target, &1.context}) == [
             {"next", "https://example.com/next", "https://example.com/pages/current"},
             {"prev", "https://example.com/next", "https://example.com/pages/current"}
           ]

    assert env.opts[:rels] == %{
             "next" => "https://example.com/next",
             "prev" => "https://example.com/next"
           }
  end

  test "normalizes registered relation types to lowercase" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok, Tesla.put_header(env, "link", ~s(</next>; rel=NeXt))}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")
    assert [%{rel: "next", target: "https://example.com/next"}] = env.opts[:links]
    assert env.opts[:rels] == %{"next" => "https://example.com/next"}
  end

  test "normalizes extension relation types without changing target URI case" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         Tesla.put_header(
           env,
           "link",
           ~s(</CaseSensitive>; rel="HTTPS://EXAMPLE.COM/REL/NEXT")
         )}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")

    assert [%{rel: "https://example.com/rel/next", target: "https://example.com/CaseSensitive"}] =
             env.opts[:links]

    assert env.opts[:rels] == %{
             "https://example.com/rel/next" => "https://example.com/CaseSensitive"
           }
  end

  test "collapses repeated mixed-case relations only in the legacy map" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         Tesla.put_header(
           env,
           "link",
           ~s(</first>; rel=Next, </second>; rel=nExT)
         )}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")

    assert Enum.map(env.opts[:links], &{&1.rel, &1.target}) == [
             {"next", "https://example.com/first"},
             {"next", "https://example.com/second"}
           ]

    assert env.opts[:rels] == %{"next" => "https://example.com/second"}
  end

  test "retains an anchored link's context without projecting it as a current relation" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link", ~s(</own>; rel=self, </else>; rel=next; AnChOr="../other")}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/items/current")

    assert Enum.map(env.opts[:links], &{&1.rel, &1.target, &1.context}) == [
             {"self", "https://example.com/own", "https://example.com/items/current"},
             {"next", "https://example.com/else", "https://example.com/other"}
           ]

    assert env.opts[:rels] == %{"self" => "https://example.com/own"}
  end

  test "uses the effective request URI as context for identified GET and HEAD responses" do
    url = "https://example.com/pages/current?view=full#local"

    for {method, status} <- [
          {:get, 200},
          {:get, 203},
          {:get, 204},
          {:get, 206},
          {:get, 304},
          {:head, 200}
        ] do
      client =
        Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
          {:ok, %{env | status: status, headers: [{"link", ~s(</next>; rel=next)}]}}
        end)

      assert {:ok, env} = Tesla.request(client, method: method, url: url)
      assert [%{context: "https://example.com/pages/current?view=full"}] = env.opts[:links]
    end
  end

  test "uses Content-Location for a representation of another resource" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 201,
             headers: [
               {"Content-Location", "/representations/created"},
               {"link", ~s(<next>; rel=next)}
             ]
         }}
      end)

    assert {:ok, env} =
             Tesla.request(client, method: :post, url: "https://example.com/actions/create")

    assert [%{rel: "next", target: "https://example.com/actions/next", context: context}] =
             env.opts[:links]

    assert context == "https://example.com/representations/created"

    anonymous_client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok, %{env | status: 404, headers: [{"link", ~s(</next>; rel=next)}]}}
      end)

    assert {:ok, anonymous_env} = Tesla.get(anonymous_client, "https://example.com/missing")
    assert [%{context: nil}] = anonymous_env.opts[:links]
  end

  test "rejects malformed URI references without inventing targets or contexts" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link", ~s(<http://[>; rel=bad, <https://example.com/good>; rel=good)},
               {"link", ~s(<https://example.com/anchored>; rel=bad-anchor; anchor="http://[")}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")
    assert [%{rel: "good", target: "https://example.com/good"}] = env.opts[:links]
    assert env.opts[:rels] == %{"good" => "https://example.com/good"}

    location_client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 201,
             headers: [
               {"content-location", "http://["},
               {"link", ~s(<https://example.com/good>; rel=good)}
             ]
         }}
      end)

    assert {:ok, location_env} =
             Tesla.request(location_client, method: :post, url: "https://example.com/create")

    assert [%{context: nil}] = location_env.opts[:links]
  end

  test "omits a relative anchor when no absolute request URI can resolve it" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link", ~s(<https://example.com/a>; rel=relative; anchor="../other")},
               {"link",
                ~s(<https://example.com/b>; rel=absolute; anchor="https://other.example/")}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "/relative")
    assert [%{rel: "absolute", context: "https://other.example/"}] = env.opts[:links]
    assert env.opts[:rels] == %{}
  end

  test "does not use a malformed request URL as a resolution base" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link", ~s(<../next>; rel=next)},
               {"link", ~s(<../other>; rel=anchored; anchor="../context")}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "http://[")
    assert [%{rel: "next", target: "../next", context: nil}] = env.opts[:links]
    assert env.opts[:rels] == %{"next" => "../next"}
  end

  test "skips only the link with a valueless first anchor" do
    client =
      Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
        {:ok,
         %{
           env
           | status: 200,
             headers: [
               {"link",
                ~s(</bad>; rel=bad; anchor; anchor="https://example.com/context", </good>; rel=good)}
             ]
         }}
      end)

    assert {:ok, env} = Tesla.get(client, "https://example.com/current")
    assert [%{rel: "good", target: "https://example.com/good"}] = env.opts[:links]
    assert env.opts[:rels] == %{"good" => "https://example.com/good"}
  end

  test "decode rels" do
    assert {:ok, env} = Client.get("/rels")

    assert env.opts[:rels] == %{
             "next" => "https://api.github.com/resource?page=2",
             "last" => "https://api.github.com/resource?page=5"
           }

    assert {:ok, unquoted_env} = Client.get("/rels-with-no-quotes")

    assert unquoted_env.opts[:rels] == %{
             "next" => "https://api.github.com/resource?page=2",
             "last" => "https://api.github.com/resource?page=5"
           }

    assert {:ok, unquoted_env} = Client.get("/rels-with-semi-colon-in-quote")

    assert unquoted_env.opts[:rels] == %{
             "next" => "https://api.github.com/resource?page=2",
             "last" => "https://api.github.com/resource?page=5",
             "some;back" => "https://api.github.com/resource?page=5"
           }
  end

  describe "Link header syntax" do
    defp decode(link) do
      client =
        Tesla.client([Tesla.Middleware.DecodeRels], fn env ->
          {:ok, Tesla.put_header(env, "link", link)}
        end)

      assert {:ok, env} = Tesla.get(client, "/")
      env.opts[:rels]
    end

    test "ignores parameters other than rel" do
      assert decode(~s(</app.css>; rel=preload; as=style)) == %{"preload" => "/app.css"}
      assert decode(~s(</?page=2>; rel="next"; title="Page 2")) == %{"next" => "/?page=2"}
      assert decode(~s(</?page=2>; title="a, b; rel=c"; rel="next")) == %{"next" => "/?page=2"}
      assert decode(~s(</app.js>; crossorigin; rel=preload)) == %{"preload" => "/app.js"}
    end

    test "allows a comma in the target" do
      assert decode(~s(</?ids=1,2&page=2>; rel="next", </?ids=1,2&page=9>; rel="last")) == %{
               "next" => "/?ids=1,2&page=2",
               "last" => "/?ids=1,2&page=9"
             }
    end

    test "allows any whitespace around separators and any case of the parameter name" do
      assert decode(~s(</a>;rel="next",</b> ; REL = "last")) == %{"next" => "/a", "last" => "/b"}
    end

    test "unescapes a quoted value" do
      assert decode(~S(</a>; rel="a\"b")) == %{~S(a"b) => "/a"}
    end

    test "uses the first rel of a link" do
      assert decode(~s(</a>; rel="next"; rel="last")) == %{"next" => "/a"}
    end

    test "does not use a later rel after a valueless first rel" do
      assert decode(~s(</a>; rel; rel=next)) == %{}
    end

    test "skips a link without rel" do
      assert decode(~s(</a>; title="A", </b>, </c>; rel="next")) == %{"next" => "/c"}
    end

    test "does not raise on a malformed header" do
      assert decode("") == %{}
      assert decode("next") == %{}
      assert decode(~s(</a>; rel="next)) == %{}
    end

    test "does not parse a link inside an unterminated quoted parameter" do
      assert decode(~s(</a>; title="unterminated, </b>; rel=last)) == %{}
    end

    test "does not parse rel inside a malformed parameter" do
      assert decode(~s(</a>; title "x; rel=evil")) == %{}
    end
  end

  test "skip if no Link header" do
    assert {:ok, env} = Client.get("/")

    assert env.opts[:rels] == nil
  end

  defmodule ErrorClient do
    use Tesla

    plug Tesla.Middleware.DecodeRels

    adapter fn _env -> {:error, :econnrefused} end
  end

  test "passes an adapter error through untouched" do
    assert {:error, :econnrefused} = ErrorClient.get("/rels")
  end
end
