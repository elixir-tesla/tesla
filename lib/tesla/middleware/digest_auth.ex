defmodule Tesla.Middleware.DigestAuth do
  @moduledoc """
  Digest access authentication middleware.

  [Wiki on the topic](https://en.wikipedia.org/wiki/Digest_access_authentication)

  Selects the first Digest challenge that offers `auth` quality of protection
  (`qop`) and uses MD5, the default when `algorithm` is absent. If no challenge
  is supported, the middleware returns the original 401 response without
  sending the request body.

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
    handshake_env = %{
      env
      | method: env.opts[:pre_auth_method] || env.method,
        headers: Enum.reject(env.headers, &body_framing_header?/1),
        body: nil
    }

    with {:ok, response} <- Tesla.run(handshake_env, next) do
      case Enum.find_value(Tesla.get_headers(response, "www-authenticate"), &digest_challenge/1) do
        nil when response.status == 401 ->
          {:ok, response}

        nil ->
          Tesla.run(env, next)

        challenge ->
          headers = authorization_header(env, response, challenge, opts || %{})
          env |> Tesla.put_headers(headers) |> Tesla.run(next)
      end
    end
  end

  defp body_framing_header?({name, _value}) do
    String.downcase(to_string(name)) in ["content-length", "transfer-encoding"]
  end

  defp authorization_header(env, response, challenge, opts) do
    # Sign the decoded values, but echo quoted pairs exactly as the server sent them.
    auth_vars = %{
      username: opts[:username] || "",
      password: opts[:password] || "",
      path: request_target(response),
      auth: %{"realm" => unescape(challenge["realm"]), "nonce" => unescape(challenge["nonce"])},
      method: env.method |> to_string |> String.upcase(),
      client_nonce: (opts[:cnonce_fn] || (&cnonce/0)).(),
      nc: opts[:nc] || "00000000"
    }

    [
      {"username", auth_vars.username},
      {"realm", challenge["realm"]},
      {"uri", auth_vars.path},
      {"nonce", challenge["nonce"]},
      {"opaque", challenge["opaque"]},
      {"nc", auth_vars.nc},
      {"cnonce", auth_vars.client_nonce},
      {"response", response(auth_vars)},
      {"algorithm", "MD5"},
      {"qop", "auth"}
    ]
    # `opaque` is echoed back only when the server sent one
    |> Enum.reject(&match?({"opaque", nil}, &1))
    |> create_header()
  end

  # The digest `uri` must be the request-target the adapter sends, query string included.
  defp request_target(env) do
    uri = env |> Tesla.build_url() |> URI.parse()
    Tesla.Adapter.Shared.prepare_path(uri.path, uri.query)
  end

  defp single_header_val({k, v}) when k in ~w(nc qop algorithm), do: "#{k}=#{v}"
  defp single_header_val({k, v}), do: "#{k}=\"#{v}\""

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

  # A comma separates both challenges and auth-params. Consume one complete item
  # at a time so quoted commas and tokens in credentials cannot start a scheme.
  # https://www.rfc-editor.org/rfc/rfc9110#section-11.6.1
  @token ~S/[!#$%&'*+.^_`|~0-9A-Za-z-]++/
  @token68 ~S<[a-zA-Z0-9._~+/-]++=*+>
  @quoted_string ~S/"(?:[^"\\\x00-\x08\x0a-\x1f\x7f]++|\\[\t\x20-\x7e\x80-\xff])*+"/
  @challenge_item ~r/
    \A(?:
      (?:(#{@token})[ \t]+)?(#{@token})[ \t]*=[ \t]*(#{@quoted_string}|#{@token})
      | #{@token}(?:[ \t]+#{@token68})?
    )
    [ \t]*(?:,|\z)
  /x

  defp digest_challenge(header), do: digest_challenge(header, nil)

  defp digest_challenge("", params), do: supported_challenge(params)

  defp digest_challenge(<<char, rest::binary>>, params) when char in [?\s, ?\t, ?,],
    do: digest_challenge(rest, params)

  defp digest_challenge(header, params) do
    case Regex.run(@challenge_item, header) do
      [item, "", key, value] ->
        digest_challenge(rest(header, item), put_param(params, key, value))

      [item, scheme, key, value] ->
        supported_challenge(params) ||
          digest_challenge(rest(header, item), start_challenge(scheme, key, value))

      [item] ->
        supported_challenge(params) || digest_challenge(rest(header, item), nil)

      nil ->
        nil
    end
  end

  defp rest(header, item) do
    binary_part(header, byte_size(item), byte_size(header) - byte_size(item))
  end

  defp start_challenge(scheme, key, value) do
    if String.downcase(scheme, :ascii) == "digest", do: put_param(%{}, key, value)
  end

  defp put_param(nil, _key, _value), do: nil

  defp put_param(params, key, value) do
    key = String.downcase(key, :ascii)
    unless Map.has_key?(params, key), do: Map.put(params, key, strip_quotes(value))
  end

  defp strip_quotes(<<?", rest::binary>>), do: binary_part(rest, 0, byte_size(rest) - 1)
  defp strip_quotes(value), do: value

  defp unescape(value), do: Regex.replace(~r/\\(.)/, value, "\\1")

  defp supported_challenge(%{"realm" => _, "nonce" => nonce, "qop" => qop} = params)
       when nonce != "" do
    algorithm = params |> Map.get("algorithm", "MD5") |> unescape() |> String.downcase(:ascii)
    auth = ~r/(?:\A|,)[ \t]*auth[ \t]*(?:,|\z)/i

    if algorithm == "md5" and Regex.match?(auth, unescape(qop)), do: params
  end

  defp supported_challenge(_), do: nil

  defp md5(data), do: Base.encode16(:erlang.md5(data), case: :lower)

  defp cnonce, do: :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
end
