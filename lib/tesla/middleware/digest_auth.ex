defmodule Tesla.Middleware.DigestAuth do
  @moduledoc """
  Digest access authentication middleware.

  [Wiki on the topic](https://en.wikipedia.org/wiki/Digest_access_authentication)

  **NOTE**: Currently the implementation is incomplete and works only for MD5 algorithm
  and auth "quality of protection" (qop).

  ## Examples

  ```
  defmodule MyClient do
    def client(username, password, opts \\ %{}) do
      Tesla.client([
        {Tesla.Middleware.DigestAuth, Map.merge(%{username: username, password: password}, opts)}
      ])
    end
  end
  ```

  ## Options

  - `:username` - username (defaults to `""`)
  - `:password` - password (defaults to `""`)
  - `:cnonce_fn` - custom function generating client nonce (defaults to `&Tesla.Middleware.DigestAuth.cnonce/0`)
  - `:nc` - nonce counter (defaults to `"00000000"`)
  """

  @behaviour Tesla.Middleware

  @impl Tesla.Middleware
  def call(env, next, opts) do
    opts = opts || %{}

    with {:ok, headers} <- authorization_header(env, next, opts) do
      env
      |> Tesla.put_headers(headers)
      |> Tesla.run(next)
    end
  end

  defp authorization_header(env, next, opts) do
    with {:ok, vars} <- authorization_vars(env, next, opts) do
      {:ok,
       vars
       |> calculated_authorization_values
       |> create_header}
    end
  end

  defp authorization_vars(env, next, opts) do
    handshake_env = %{
      env
      | method: env.opts[:pre_auth_method] || env.method,
        headers: Enum.reject(env.headers, &body_framing_header?/1),
        body: nil
    }

    with {:ok, unauthorized_response} <- Tesla.run(handshake_env, next) do
      {:ok,
       %{
         username: opts[:username] || "",
         password: opts[:password] || "",
         path: request_target(unauthorized_response),
         auth:
           unauthorized_response
           |> Tesla.get_headers("www-authenticate")
           |> digest_challenge(),
         method: env.method |> to_string |> String.upcase(),
         client_nonce: (opts[:cnonce_fn] || (&cnonce/0)).(),
         nc: opts[:nc] || "00000000"
       }}
    end
  end

  defp body_framing_header?({name, _value}) do
    String.downcase(to_string(name)) in ["content-length", "transfer-encoding"]
  end

  defp calculated_authorization_values(%{auth: auth}) when auth == %{}, do: []

  defp calculated_authorization_values(auth_vars) do
    [
      {"username", auth_vars.username},
      {"realm", auth_vars.auth["realm"]},
      {"uri", auth_vars[:path]},
      {"nonce", auth_vars.auth["nonce"]},
      {"opaque", auth_vars.auth["opaque"]},
      {"nc", auth_vars.nc},
      {"cnonce", auth_vars.client_nonce},
      {"response", response(auth_vars)},
      # hard-coded, will not work for MD5-sess
      {"algorithm", "MD5"},
      # hard-coded, will not work for auth-int or unspecified
      {"qop", "auth"}
    ]
    # `opaque` is echoed back only when the server sent one
    |> Enum.reject(&match?({"opaque", nil}, &1))
  end

  # The digest `uri` must be the request-target the adapter sends, query string included.
  defp request_target(env) do
    uri = env |> Tesla.build_url() |> URI.parse()
    Tesla.Adapter.Shared.prepare_path(uri.path, uri.query)
  end

  defp single_header_val({k, v}) when k in ~w(nc qop algorithm), do: "#{k}=#{v}"
  defp single_header_val({k, v}), do: "#{k}=\"#{v}\""

  defp create_header([]), do: []

  defp create_header(calculated_authorization_values) do
    vals =
      calculated_authorization_values
      |> Enum.reduce([], fn val, acc -> [single_header_val(val) | acc] end)
      |> Enum.join(", ")

    [{"authorization", "Digest #{vals}"}]
  end

  defp ha1(%{username: username, auth: %{"realm" => realm}, password: password}) do
    md5("#{username}:#{realm}:#{password}")
  end

  defp ha2(%{method: method, path: path}) do
    md5("#{method}:#{path}")
  end

  defp response(%{auth: %{"nonce" => nonce}, nc: nc, client_nonce: client_nonce} = auth_vars) do
    md5("#{ha1(auth_vars)}:#{nonce}:#{nc}:#{client_nonce}:auth:#{ha2(auth_vars)}")
  end

  # Returns the parameters of the Digest challenge to answer, or an empty map when the
  # server sent none that can be answered.
  defp digest_challenge(headers) do
    challenges =
      for header <- headers,
          {"digest", %{"realm" => _, "nonce" => _} = params} <- parse_challenges(header),
          do: params

    Enum.find(challenges, List.first(challenges) || %{}, &md5_challenge?/1)
  end

  defp md5_challenge?(params) do
    String.downcase(Map.get(params, "algorithm", "MD5")) == "md5"
  end

  # A server may offer several challenges, in one header or in several, and scheme and
  # parameter names are case-insensitive. The parameters belong to the scheme they follow.
  # https://www.rfc-editor.org/rfc/rfc9110#section-11.6.1
  defp parse_challenges(header) do
    ~r/([\w!#$%&'*+.^`|~-]+)(?:\s*=\s*(?:"((?:\\.|[^"\\])*)"|([\w!#$%&'*+.^`|~-]+)))?/
    |> Regex.scan(header, capture: :all_but_first)
    |> Enum.reduce([], fn
      [scheme], challenges ->
        [{String.downcase(scheme), %{}} | challenges]

      [_key | _value], [] ->
        []

      [key | value], [{scheme, params} | challenges] ->
        [{scheme, Map.put(params, String.downcase(key), List.last(value))} | challenges]
    end)
    |> Enum.reverse()
  end

  defp md5(data), do: Base.encode16(:erlang.md5(data), case: :lower)

  defp cnonce, do: :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
end
