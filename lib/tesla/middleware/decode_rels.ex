defmodule Tesla.Middleware.DecodeRels do
  @moduledoc """
  Decode `Link` Hypermedia HTTP header into `opts[:rels]` field in response.

  ## Examples

  ```elixir
  defmodule MyClient do
    def client do
      Tesla.client([Tesla.Middleware.DecodeRels])
    end
  end

  client = MyClient.client()

  env = Tesla.get(client, "/...")

  env.opts[:rels]
  # => %{"Next" => "http://...", "Prev" => "..."}
  ```
  """

  @behaviour Tesla.Middleware

  @impl Tesla.Middleware
  def call(env, next, _opts) do
    env
    |> Tesla.run(next)
    |> parse_rels
  end

  defp parse_rels({:ok, env}), do: {:ok, parse_rels(env)}
  defp parse_rels({:error, reason}), do: {:error, reason}

  defp parse_rels(env) do
    if link = Tesla.get_header(env, "link") do
      Tesla.put_opt(env, :rels, rels(link))
    else
      env
    end
  end

  # Link       = #link-value
  # link-value = "<" URI-Reference ">" *( OWS ";" OWS [ link-param ] )
  # link-param = token BWS [ "=" BWS ( token / quoted-string ) ]
  # https://www.rfc-editor.org/rfc/rfc8288#section-3
  #
  # A comma or semicolon inside the target or a quoted string is not a separator.
  defp rels(link) do
    ~r/<([^>]*)>((?:[^,"]|"(?:[^"\\]|\\.)*")*)/
    |> Regex.scan(link, capture: :all_but_first)
    |> Enum.flat_map(fn [target, params] ->
      case rel(params) do
        nil -> []
        rel -> [{rel, target}]
      end
    end)
    |> Map.new()
  end

  # Only the first rel counts, and a link without one is skipped
  # (https://www.rfc-editor.org/rfc/rfc8288#section-3.3).
  defp rel(params) do
    ~r/;\s*([^\s;="]+)\s*(?:=\s*("(?:[^"\\]|\\.)*"|[^\s;"]+))?/
    |> Regex.scan(params, capture: :all_but_first)
    |> Enum.find_value(fn
      [name, value] -> if String.downcase(name) == "rel", do: unquote_value(value)
      [_name] -> nil
    end)
  end

  defp unquote_value("\"" <> rest) do
    rest
    |> String.slice(0..-2//1)
    |> String.replace(~r/\\(.)/, "\\1")
  end

  defp unquote_value(value), do: value
end
