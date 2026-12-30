defmodule TeslaTest do
  use ExUnit.Case
  doctest Tesla

  require Tesla

  @url "http://localhost:#{Application.compile_env(:httparrot, :http_port)}"
  @api_url "http://api.example.com"

  describe "Adapters" do
    defmodule ModuleAdapter do
      def call(env, opts) do
        {:ok, Map.put(env, :url, env.url <> "/module/" <> opts[:with])}
      end
    end

    defmodule EmptyClient do
      use Tesla
    end

    defmodule ModuleAdapterClient do
      use Tesla

      adapter ModuleAdapter, with: "someopt"
    end

    defmodule FunAdapterClient do
      use Tesla

      adapter fn env ->
        {:ok, Map.put(env, :url, env.url <> "/anon")}
      end
    end

    defmodule OptsAdapter do
      def call(env, opts) do
        {:ok, %{env | body: Tesla.Adapter.opts(env, opts)}}
      end
    end

    defmodule OptsClient do
      use Tesla
      adapter OptsAdapter, static: :always
    end

    setup do
      # clean config
      Application.delete_env(:tesla, EmptyClient)
      Application.delete_env(:tesla, ModuleAdapterClient)
      Application.delete_env(:tesla, :adapter)
      on_exit(fn -> Application.delete_env(:tesla, :adapter) end)
      :ok
    end

    test "default adapter" do
      assert Tesla.effective_adapter(EmptyClient) == {Tesla.Adapter.Httpc, :call, [[]]}
    end

    test "use adapter override from config" do
      Application.put_env(:tesla, EmptyClient, adapter: Tesla.Mock)
      assert Tesla.effective_adapter(EmptyClient) == {Tesla.Mock, :call, [[]]}
    end

    test "use adapter override with options from config" do
      Application.put_env(:tesla, EmptyClient, adapter: {Tesla.Mock, with: "someopt"})
      assert Tesla.effective_adapter(EmptyClient) == {Tesla.Mock, :call, [[with: "someopt"]]}
    end

    test "fall back to the adapter configured for the application" do
      Application.put_env(:tesla, :adapter, Tesla.Mock)
      assert Tesla.effective_adapter(EmptyClient) == {Tesla.Mock, :call, [[]]}
    end

    test "fall back to the adapter with options configured for the application" do
      Application.put_env(:tesla, :adapter, {Tesla.Mock, with: "someopt"})
      assert Tesla.effective_adapter(EmptyClient) == {Tesla.Mock, :call, [[with: "someopt"]]}
    end

    test "prefer config over module setting" do
      Application.put_env(:tesla, ModuleAdapterClient, adapter: Tesla.Mock)
      assert Tesla.effective_adapter(ModuleAdapterClient) == {Tesla.Mock, :call, [[]]}
    end

    test "ensure adapter is set" do
      assert {:ok, response} = ModuleAdapterClient.request(url: "test")
      assert response.__client__.adapter
    end

    test "execute module adapter" do
      assert {:ok, response} = ModuleAdapterClient.request(url: "test")
      assert response.url == "test/module/someopt"
    end

    test "execute anonymous function adapter" do
      assert {:ok, response} = FunAdapterClient.request(url: "test")
      assert response.url == "test/anon"
    end

    test "pass only :adapter opts to adapter" do
      assert {:ok, env} = OptsClient.get("/")
      assert env.body == [static: :always]

      assert {:ok, env} = OptsClient.get("/", opts: [ignore: :me])
      assert env.body == [static: :always]

      assert {:ok, env} = OptsClient.get("/", opts: [adapter: [include: :me]])
      assert env.body == [static: :always, include: :me]

      assert {:ok, env} = OptsClient.get("/", opts: [adapter: [static: :override]])
      assert env.body == [static: :override]
    end
  end

  describe "Middleware" do
    defmodule AppendOne do
      @behaviour Tesla.Middleware

      def call(env, next, _opts) do
        env
        |> Map.put(:url, "#{env.url}/1")
        |> Tesla.run(next)
      end
    end

    defmodule AppendWith do
      @behaviour Tesla.Middleware

      def call(env, next, opts) do
        env
        |> Map.update!(:url, fn url -> url <> "/MB" <> opts[:with] end)
        |> Tesla.run(next)
        |> case do
          {:ok, env} ->
            {:ok, Map.update!(env, :url, fn url -> url <> "/MA" <> opts[:with] end)}

          error ->
            error
        end
      end
    end

    defmodule AppendClient do
      use Tesla

      plug AppendOne
      plug AppendWith, with: "1"
      plug AppendWith, with: "2"

      adapter fn env -> {:ok, env} end
    end

    test "execute middleware top down" do
      assert {:ok, response} = AppendClient.get("one")
      assert response.url == "one/1/MB1/MB2/MA2/MA1"
    end

    test "run an anonymous function middleware followed by the rest of the stack" do
      middleware = fn env, next -> Tesla.run(%{env | url: env.url <> "/mw"}, next) end
      adapter = fn env -> {:ok, %{env | url: env.url <> "/adapter"}} end

      assert {:ok, env} =
               Tesla.run(%Tesla.Env{url: "one"}, [{:fn, middleware}, {:fn, adapter}])

      assert env.url == "one/mw/adapter"
    end
  end

  describe "deprecated builders" do
    test "build_adapter wraps a function into a client" do
      adapter = fn env -> {:ok, %{env | body: "from adapter"}} end

      client = apply(Tesla, :build_adapter, [adapter])

      assert {:ok, env} = Tesla.get(client, "/")
      assert env.body == "from adapter"
    end
  end

  describe "Dynamic client" do
    defmodule DynamicClient do
      use Tesla

      adapter fn env ->
        if String.ends_with?(env.url, "/cached") do
          {:ok, %{env | body: "cached", status: 304}}
        else
          Tesla.run_default_adapter(env)
        end
      end

      def help(client \\ %Tesla.Client{}) do
        get(client, "/help")
      end
    end

    test "override adapter - Tesla.client" do
      client =
        Tesla.client([], fn env ->
          {:ok, %{env | body: "new"}}
        end)

      assert {:ok, %{body: "new"}} = DynamicClient.help(client)
    end

    test "statically override adapter" do
      assert {:ok, %{status: 200}} = DynamicClient.get(@url <> "/ip")
      assert {:ok, %{status: 304}} = DynamicClient.get(@url <> "/cached")
    end
  end

  describe "request API" do
    defmodule SimpleClient do
      use Tesla

      adapter fn
        %{url: "/error"} -> {:error, :generic}
        env -> {:ok, env}
      end
    end

    test "basic request" do
      assert {:ok, response} =
               SimpleClient.request(url: "/", method: :post, query: [page: 1], body: "data")

      assert response.method == :post
      assert response.url == "/"
      assert response.query == [page: 1]
      assert response.body == "data"
    end

    test "shortcut function" do
      assert {:ok, response} = SimpleClient.get("/get")
      assert response.method == :get
      assert response.url == "/get"
    end

    test "shortcut function with body" do
      assert {:ok, response} = SimpleClient.post("/post", "some-data")
      assert response.method == :post
      assert response.url == "/post"
      assert response.body == "some-data"
    end

    test "query shortcut function (RFC 10008)" do
      assert {:ok, response} = SimpleClient.query("/orders", "select=surname&limit=10")
      assert response.method == :query
      assert response.url == "/orders"
      assert response.body == "select=surname&limit=10"
    end

    test "better errors when given nil opts" do
      assert_raise FunctionClauseError, fn ->
        SimpleClient.get("/", nil)
      end
    end

    test "return error tuple for normal functions" do
      assert {:error, :generic} = SimpleClient.get("/error")
    end

    test "raise for bang variants" do
      assert_raise Tesla.Error, ~r//, fn ->
        SimpleClient.get!("/error")
      end
    end
  end

  alias Tesla.Env
  import Tesla

  describe "get_headers/2" do
    test "none matching" do
      env = %Env{headers: [{"server", "Cowboy"}]}
      assert get_headers(env, "cookie") == []
    end

    test "multiple matches matching" do
      env = %Env{headers: [{"cookie", "chocolate"}, {"cookie", "biscuits"}]}
      assert get_headers(env, "cookie") == ["chocolate", "biscuits"]
    end
  end

  describe "put_header/3" do
    test "add new header" do
      env = %Env{}
      env = put_header(env, "server", "Cowboy")
      assert get_header(env, "server") == "Cowboy"
    end

    test "override existing header" do
      env = %Env{headers: [{"server", "Cowboy"}]}
      env = put_header(env, "server", "nginx")
      assert get_header(env, "server") == "nginx"
    end
  end

  describe "put_headers/2" do
    test "add headers to env existing header" do
      env = %Env{}
      assert get_header(env, "server") == nil

      env = Tesla.put_headers(env, [{"server", "Cowboy"}, {"content-length", "100"}])
      assert get_header(env, "server") == "Cowboy"
      assert get_header(env, "content-length") == "100"

      env = Tesla.put_headers(env, [{"server", "nginx"}, {"content-type", "text/plain"}])
      assert get_header(env, "server") == "Cowboy"
      assert get_header(env, "content-length") == "100"
      assert get_header(env, "content-type") == "text/plain"
    end

    test "add multiple headers with the same name" do
      env = %Env{}
      env = Tesla.put_headers(env, [{"cookie", "chocolate"}, {"cookie", "biscuits"}])
      assert get_headers(env, "cookie") == ["chocolate", "biscuits"]
    end
  end

  describe "delete_header/2" do
    test "delete all headers with given name" do
      env = %Env{headers: [{"cookie", "chocolate"}, {"server", "Cowboy"}, {"cookie", "biscuits"}]}
      env = delete_header(env, "cookie")
      assert get_header(env, "cookie") == nil
      assert get_header(env, "server") == "Cowboy"
    end
  end

  describe "build_url/2" do
    test "returns URL with query params from keyword list" do
      query_params = [user: 3, page: 2]
      assert build_url(@api_url, query_params) == @api_url <> "?user=3&page=2"
    end

    test "returns URL with query params from nested keyword list" do
      query_params = [nested: [more_nested: [argument: 1]]]

      assert build_url(@api_url, query_params) ==
               @api_url <> "?nested%5Bmore_nested%5D%5Bargument%5D=1"
    end

    test "returns URL with query params from tuple list" do
      query_params = [{"user", 3}, {"page", 2}]
      assert build_url(@api_url, query_params) == @api_url <> "?user=3&page=2"
    end

    test "returns URL with query params from nested tuple list" do
      query_params = [{"nested", [{"more_nested", [{"argument", 1}]}]}]

      assert build_url(@api_url, query_params) ==
               @api_url <> "?nested%5Bmore_nested%5D%5Bargument%5D=1"
    end

    test "returns URL with query params from nested map" do
      query_params = %{filters: %{direction: "asc", name: "dave", pagination: %{page: 1}}}

      assert URI.decode_query(
               build_url(@api_url, query_params)
               |> URI.parse()
               |> Map.fetch!(:query)
             ) ==
               %{
                 "filters[direction]" => "asc",
                 "filters[name]" => "dave",
                 "filters[pagination][page]" => "1"
               }
    end

    test "returns URL with query params from map" do
      query_params = %{b: 2, a: 1}

      assert URI.decode_query(
               build_url(@api_url, query_params)
               |> URI.parse()
               |> Map.fetch!(:query)
             ) ==
               %{"a" => "1", "b" => "2"}
    end

    test "returns URL with query params from nested maps" do
      query_params = %{filters: %{b: 2, a: 1}}

      assert URI.decode_query(
               build_url(@api_url, query_params)
               |> URI.parse()
               |> Map.fetch!(:query)
             ) ==
               %{"filters[a]" => "1", "filters[b]" => "2"}
    end

    test "treats structs as scalar query values" do
      assert build_url(@api_url, on: ~D[2026-04-21]) == @api_url <> "?on=2026-04-21"
    end

    test "returns URL with new query params concated from keyword list" do
      url_with_param = @api_url <> "?user=4"
      query_params = [page: 2, status: true]
      assert build_url(url_with_param, query_params) == @api_url <> "?user=4&page=2&status=true"
    end

    test "puts the query params in front of the fragment" do
      assert build_url(@api_url <> "#top", page: 2) == @api_url <> "?page=2#top"
      assert build_url(@api_url <> "?user=4#top", page: 2) == @api_url <> "?user=4&page=2#top"
    end

    test "does not mistake a question mark in the fragment for a query" do
      assert build_url(@api_url <> "#/route?tab=1", page: 2) ==
               @api_url <> "?page=2#/route?tab=1"
    end

    test "returns normal URL when query list is empty" do
      assert build_url(@api_url, []) == @api_url
    end

    test "returns normal URL when query map is empty" do
      assert build_url(@api_url, %{}) == @api_url
    end

    test "does not append separator when empty query map is used with existing query params" do
      assert build_url(@api_url <> "?user=4", %{}) == @api_url <> "?user=4"
    end

    test "returns error when passing wrong params" do
      wrong_url = 2
      wrong_query = :test

      assert_raise FunctionClauseError, fn ->
        build_url(wrong_url, wrong_query)
      end
    end
  end

  describe "build_url/3" do
    test "encoding www_form" do
      query_params = [name: "foo bar", page: 2]
      assert build_url(@api_url, query_params, :www_form) == @api_url <> "?name=foo+bar&page=2"
      assert build_url(@api_url, query_params, :www_form) == build_url(@api_url, query_params)
    end

    test "encoding rfc3986" do
      query_params = [name: "foo bar", page: 2]
      assert build_url(@api_url, query_params, :rfc3986) == @api_url <> "?name=foo%20bar&page=2"
    end

    test "default encoding www_form" do
      query_params = [name: "foo bar", page: 2]
      assert build_url(@api_url, query_params, :www_form) == build_url(@api_url, query_params)
    end

    test "encoding with custom function" do
      query_params = [name: "foo bar", page: 2]

      assert build_url(@api_url, query_params, &TestSupport.custom_query_encoder/1) ==
               @api_url <> "?name=foo+bar&page=2"
    end

    test "whole query string" do
      query_string = Tesla.OpenAPI.QueryString.raw!("foo=a+%2B+b&bar=true")

      assert build_url(@api_url, query_string) == @api_url <> "?foo=a+%2B+b&bar=true"
    end

    test "whole form-urlencoded query string" do
      query_string = Tesla.OpenAPI.QueryString.form!(foo: "a + b", bar: true)

      assert build_url(@api_url, query_string) == @api_url <> "?foo=a+%2B+b&bar=true"
    end

    test "whole query string ignores custom query encoders" do
      query_string = Tesla.OpenAPI.QueryString.raw!("foo=a+%2B+b&bar=true")

      assert build_url(@api_url, query_string, fn _query ->
               raise "should not be called"
             end) == @api_url <> "?foo=a+%2B+b&bar=true"
    end

    test "whole query string rejects URLs with existing query params" do
      query_string = Tesla.OpenAPI.QueryString.raw!("page=2")

      assert_raise Tesla.OpenAPI.QueryStringError, ~r/already contains a query string/, fn ->
        build_url(@api_url <> "?user=3", query_string)
      end
    end
  end

  describe "build_url/1" do
    test "returns URL with query params from Tesla.Env struct" do
      env = %Tesla.Env{url: @api_url, query: [user: 3, page: 2]}
      assert Tesla.build_url(env) == @api_url <> "?user=3&page=2"
    end

    test "returns URL with query params from Tesla.Env struct using nested map" do
      env = %Tesla.Env{url: @api_url, query: %{filters: %{pagination: %{page: 1}}}}

      assert URI.decode_query(Tesla.build_url(env) |> URI.parse() |> Map.fetch!(:query)) ==
               %{"filters[pagination][page]" => "1"}
    end

    test "returns URL with query params from Tesla.Env struct using custom encoding function" do
      env =
        %Tesla.Env{
          url: @api_url,
          query: [user_name: "John Smith"],
          opts: [query_encoding: &TestSupport.custom_query_encoder/1]
        }

      assert Tesla.build_url(env) == @api_url <> "?user_name=John+Smith"
    end

    test "returns URL with whole query string from Tesla.Env struct" do
      env = %Tesla.Env{
        url: @api_url,
        query: Tesla.OpenAPI.QueryString.raw!("foo=a+%2B+b&bar=true")
      }

      assert Tesla.build_url(env) == @api_url <> "?foo=a+%2B+b&bar=true"
    end
  end

  describe "encode_query/2" do
    test "whole query string returns its serialized value" do
      query_string = Tesla.OpenAPI.QueryString.raw!("foo=a+%2B+b&bar=true")

      assert Tesla.encode_query(query_string, fn _query ->
               raise "should not be called"
             end) == "foo=a+%2B+b&bar=true"
    end
  end
end
