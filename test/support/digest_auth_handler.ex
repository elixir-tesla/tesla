defmodule Tesla.TestSupport.DigestAuthHandler do
  @behaviour :cowboy_handler

  @realm "testrealm@host.com"
  @nonce "dcd98b7102dd2f0e8b11d0f600bfb0c093"

  def init(req, state) do
    target = request_target(req)

    if :cowboy_req.method(req) == "GET" and target == state.target and
         authorized?(:cowboy_req.header("authorization", req), state, target) do
      req = :cowboy_req.reply(200, %{}, "authorized", req)
      {:ok, req, state}
    else
      challenge =
        ~s(Digest realm="#{@realm}", qop="auth", nonce="#{@nonce}", opaque="#{state.opaque_wire}")

      req = :cowboy_req.reply(401, %{"www-authenticate" => challenge}, "", req)
      {:ok, req, state}
    end
  end

  defp request_target(req) do
    path = :cowboy_req.path(req)

    case :cowboy_req.qs(req) do
      "" -> path
      query -> path <> "?" <> query
    end
  end

  defp authorized?(nil, _state, _target), do: false

  defp authorized?(header, state, target) do
    try do
      case :cow_http_hd.parse_authorization(header) do
        {:digest, params} ->
          fields = Map.new(params)

          fields["username"] == "Mufasa" and
            fields["realm"] == @realm and
            fields["nonce"] == @nonce and
            fields["uri"] == target and
            fields["qop"] == "auth" and
            fields["nc"] == "00000001" and
            fields["cnonce"] == "0a4f113b" and
            fields["algorithm"] == "MD5" and
            fields["response"] == state.response and
            Map.fetch(fields, "opaque") == {:ok, state.opaque}

        _other ->
          false
      end
    rescue
      _error -> false
    end
  end
end
