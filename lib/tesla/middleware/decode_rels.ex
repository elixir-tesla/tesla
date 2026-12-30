defmodule Tesla.Middleware.DecodeRels do
  @moduledoc """
  Decode `Link` response header fields into response options.

  When a response has a `Link` field, the middleware sets:

    * `opts[:links]` to an ordered list of `%Tesla.Middleware.DecodeRels.Link{}` values.
      Each relation type has its own entry, so repeated relation types retain their
      targets and contexts.
    * `opts[:rels]` to a relation-to-target map for existing callers. The last
      unanchored link with a relation type wins. Links with an `anchor` parameter
      are omitted because this map has no place for their context.

  Relation types are lowercase in both outputs.

  Relative targets and anchors are resolved against the effective request URL when
  it is absolute. With a relative request URL and no absolute base, a relative
  target remains a reference and links with a relative anchor are omitted.
  For GET or HEAD responses with status 200, 203, 204, 206, or 304, the default
  context is the effective request URL. Other responses use `Content-Location`
  when available; otherwise the context is `nil`.

  See [RFC 8288](https://www.rfc-editor.org/rfc/rfc8288#section-3) for `Link`
  field semantics.

  ## Examples

  ```elixir
  defmodule MyClient do
    def client do
      Tesla.client([Tesla.Middleware.DecodeRels])
    end
  end

  client = MyClient.client()

  {:ok, env} = Tesla.get(client, "https://example.com/...")

  env.opts[:rels]
  # => %{"next" => "https://example.com/next"}

  Enum.map(env.opts[:links], &{&1.rel, &1.target})
  # => [{"next", "https://example.com/next"}]
  ```
  """

  @behaviour Tesla.Middleware

  defmodule Link do
    @moduledoc """
    A relation extracted from a `Link` response field.

    `rel` is one lowercase relation type and `target` is its URI reference, resolved when
    the request URL provides an absolute base. `context` identifies the resource
    the relation applies to, or is `nil` for an unidentified representation.
    `anchored?` records whether an `anchor` parameter supplied the context.
    """

    @enforce_keys [:rel, :target, :context]
    defstruct [:rel, :target, :context, anchored?: false]

    @type t :: %__MODULE__{
            rel: String.t(),
            target: String.t(),
            context: String.t() | nil,
            anchored?: boolean()
          }
  end

  @impl Tesla.Middleware
  def call(env, next, _opts) do
    env
    |> Tesla.run(next)
    |> parse_rels
  end

  defp parse_rels({:ok, env}), do: {:ok, parse_rels(env)}
  defp parse_rels({:error, reason}), do: {:error, reason}

  defp parse_rels(env) do
    case link_headers(env) do
      [] ->
        env

      header_values ->
        request_uri = request_uri(env)
        context = response_context(env, request_uri)
        links = parse_links(header_values, request_uri, context)

        env
        |> Tesla.put_opt(:links, links)
        |> Tesla.put_opt(:rels, rels(links))
    end
  end

  defp link_headers(env), do: header_values(env, "link")

  defp header_values(%Tesla.Env{headers: headers}, key) do
    for {name, value} <- headers, String.downcase(name, :ascii) == key, do: value
  end

  # A comma or semicolon inside the target or a quoted string is not a separator.
  # A response may also send several `Link` headers instead of one list.
  defp parse_links(header_values, request_uri, context) do
    header_values
    |> Enum.flat_map(&link_values/1)
    |> Enum.flat_map(&parse_link_value(&1, request_uri, context))
  end

  defp rels(links) do
    links
    |> Enum.reject(& &1.anchored?)
    |> Map.new(fn %Link{rel: rel, target: target} -> {rel, target} end)
  end

  defp parse_link_value(value, request_uri, context) do
    link_value_pattern = ~r/\A\s*<([^>]*)>((?:[^,"]|"(?:[^"\\]|\\.)*")*)\z/

    case Regex.run(link_value_pattern, value, capture: :all_but_first) do
      [target, params] ->
        with parameters when is_list(parameters) <- parameters(params),
             rel when is_binary(rel) <- rel(parameters),
             {:ok, target} <- target_uri(request_uri, target),
             {link_context, anchored?} <- link_context(parameters, request_uri, context) do
          for relation <- String.split(rel, " ", trim: true) do
            %Link{
              rel: String.downcase(relation, :ascii),
              target: target,
              context: link_context,
              anchored?: anchored?
            }
          end
        else
          _ -> []
        end

      _ ->
        []
    end
  end

  defp request_uri(env) do
    case env |> Tesla.build_url() |> URI.new() do
      {:ok, %URI{scheme: nil}} -> nil
      {:ok, uri} -> %{uri | fragment: nil}
      {:error, _reason} -> nil
    end
  end

  defp response_context(%Tesla.Env{method: method, status: status}, %URI{} = request_uri)
       when method in [:get, :head] and status in [200, 203, 204, 206, 304],
       do: URI.to_string(request_uri)

  defp response_context(env, request_uri) do
    case header_values(env, "content-location") do
      [location | _] -> content_location_context(request_uri, location)
      [] -> nil
    end
  end

  defp content_location_context(request_uri, location),
    do: absolute_uri(request_uri, location)

  defp target_uri(request_uri, reference) do
    case URI.new(reference) do
      {:ok, uri} when is_struct(request_uri, URI) ->
        {:ok, request_uri |> URI.merge(uri) |> URI.to_string()}

      {:ok, _uri} ->
        {:ok, reference}

      {:error, _reason} ->
        :error
    end
  end

  defp absolute_uri(request_uri, reference) do
    case URI.new(reference) do
      {:ok, uri} when is_struct(request_uri, URI) ->
        request_uri |> URI.merge(uri) |> URI.to_string()

      {:ok, %URI{scheme: nil}} ->
        nil

      {:ok, uri} ->
        URI.to_string(uri)

      {:error, _reason} ->
        nil
    end
  end

  defp link_values(link), do: link_values(link, [], [], :plain)

  defp link_values(<<>>, current, values, :plain),
    do: Enum.reverse([IO.iodata_to_binary(Enum.reverse(current)) | values])

  defp link_values(<<>>, _current, values, _state), do: Enum.reverse(values)

  defp link_values(<<",", rest::binary>>, current, values, :plain) do
    link_values(rest, [], [IO.iodata_to_binary(Enum.reverse(current)) | values], :plain)
  end

  defp link_values(<<"<", rest::binary>>, current, values, :plain) do
    link_values(rest, [?< | current], values, :target)
  end

  defp link_values(<<">", rest::binary>>, current, values, :target) do
    link_values(rest, [?> | current], values, :plain)
  end

  defp link_values(<<"\"", rest::binary>>, current, values, :plain) do
    link_values(rest, [?" | current], values, :quoted)
  end

  defp link_values(<<"\\", rest::binary>>, current, values, :quoted) do
    link_values(rest, [?\\ | current], values, :escape)
  end

  defp link_values(<<"\"", rest::binary>>, current, values, :quoted) do
    link_values(rest, [?" | current], values, :plain)
  end

  defp link_values(<<char, rest::binary>>, current, values, :escape) do
    link_values(rest, [char | current], values, :quoted)
  end

  defp link_values(<<char, rest::binary>>, current, values, state) do
    link_values(rest, [char | current], values, state)
  end

  # Only the first rel counts, and a link without one is skipped
  # (https://www.rfc-editor.org/rfc/rfc8288#section-3.3).
  defp parameters(params) do
    valid_parameters_pattern =
      ~r/\A(?:\s*;\s*[^\s;="]+(?:\s*=\s*(?:"(?:[^"\\]|\\.)*"|[^\s;"]+))?)*\s*\z/

    if Regex.match?(valid_parameters_pattern, params) do
      parameter_pattern = ~r/;\s*([^\s;="]+)\s*(?:=\s*("(?:[^"\\]|\\.)*"|[^\s;"]+))?/

      Regex.scan(parameter_pattern, params, capture: :all_but_first)
    end
  end

  defp rel(parameters) do
    case first_parameter(parameters, "rel") do
      [_name, value] -> unquote_value(value)
      _ -> nil
    end
  end

  defp link_context(parameters, request_uri, context) do
    case first_parameter(parameters, "anchor") do
      nil ->
        {context, false}

      [_name, value] ->
        case absolute_uri(request_uri, unquote_value(value)) do
          nil -> nil
          anchor -> {anchor, true}
        end

      _ ->
        nil
    end
  end

  defp first_parameter(parameters, name) do
    Enum.find(parameters, fn [parameter_name | _] ->
      String.downcase(parameter_name, :ascii) == name
    end)
  end

  defp unquote_value("\"" <> rest) do
    escaped_character_pattern = ~r/\\(.)/

    rest
    |> String.slice(0..-2//1)
    |> String.replace(escaped_character_pattern, "\\1")
  end

  defp unquote_value(value), do: value
end
