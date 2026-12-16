defmodule Revix.Overpass do
  @moduledoc """
  Owns calls to the OpenStreetMap Overpass API and turning its elements into
  place attributes.
  """

  require Logger

  alias Revix.Ecto.OsmElementType

  @default_api_url "https://overpass-api.de/api"
  @max_size 67_108_864

  # The nearby search is interactive, so it gives up sooner than a sync.
  @search_limits [query_timeout: 10, receive_timeout: 13_000, max_retries: 1]
  @fetch_limits [query_timeout: 15, receive_timeout: 20_000, max_retries: 2]
  # A sync falls back to the element's addr tags when the boundary lookup
  # fails, so it is not worth waiting long or retrying.
  @boundary_limits [query_timeout: 5, receive_timeout: 8_000, max_retries: 0]
  @log_excerpt_length 500

  def search_nearby(lat, lon, radius)
      when is_float(lat) and is_float(lon) and is_number(radius) do
    with {:ok, body} <- post_query(:search_nearby, build_query(lat, lon, radius)) do
      {:ok, parse_elements(body, lat, lon)}
    end
  end

  defp build_query(lat, lon, radius) do
    """
    #{query_settings(:search_nearby)}
    nwr(around:#{radius},#{lat},#{lon})[name]->.named;
    is_in(#{lat},#{lon})->.containing;
    (
      nwr.named[tourism];
      nwr.named[amenity];
      nwr.named[historic];
      nwr.named[leisure];
      nwr.named[shop];
      nwr.named[aeroway=aerodrome];
      nwr.named[railway=station];
      node.named[highway=bus_stop];
      node.named[railway=tram_stop];
      rel(pivot.containing)[name][boundary=administrative][admin_level~"^([6-9]|10)$"];
    );
    out tags center;
    rel(pivot.containing)[boundary=administrative][admin_level~"^(2|4)$"];
    out tags;
    """
  end

  def fetch_element(osm_type, osm_id)
      when osm_type in [:node, :way, :relation] and is_integer(osm_id) do
    kind = {:fetch, osm_type, osm_id}

    query = """
    #{query_settings(kind)}
    #{osm_type}(#{osm_id});
    out tags center;
    """

    with {:ok, body} <- post_query(kind, query),
         {:ok, element} <- first_element(body),
         {:ok, place} <- parse_single_element(element) do
      {:ok, Map.put(place, :situation, parse_situation(element["tags"], boundaries_at(place)))}
    end
  end

  # The country, state, and city boundaries around a point. A failed lookup
  # leaves the situation to the element's own addr tags.
  defp boundaries_at(%{lat: lat, lon: lon}) do
    kind = {:boundaries, lat, lon}

    query = """
    #{query_settings(kind)}
    is_in(#{lat},#{lon})->.a;
    rel(pivot.a)[boundary=administrative][admin_level~"^(2|4|8)$"];
    out tags;
    """

    kind |> post_query(query) |> boundary_tags()
  end

  defp boundary_tags({:ok, %{"elements" => elements}}), do: boundary_tags(elements)
  defp boundary_tags({:error, _reason}), do: []

  defp boundary_tags(elements) when is_list(elements) do
    for %{"type" => "relation", "tags" => %{"boundary" => "administrative"} = tags} <- elements,
        do: tags
  end

  defp limits(:search_nearby), do: @search_limits
  defp limits({:fetch, _osm_type, _osm_id}), do: @fetch_limits
  defp limits({:boundaries, _lat, _lon}), do: @boundary_limits

  defp query_settings(kind) do
    "[out:json][timeout:#{limits(kind)[:query_timeout]}][maxsize:#{@max_size}];"
  end

  defp first_element(%{"elements" => [element | _]}), do: {:ok, element}
  defp first_element(_), do: {:error, :not_found}

  defp post_query(kind, query) do
    plug = Application.get_env(:revix, :overpass_req_plug)
    opts = req_opts(kind) |> Keyword.put(:form, data: query)
    opts = if plug, do: Keyword.put(opts, :plug, plug), else: opts

    started = System.monotonic_time(:millisecond)
    response = Req.post(interpreter_url(), opts)
    elapsed = System.monotonic_time(:millisecond) - started

    log_response(response, "[overpass] #{inspect(kind)}", elapsed)
    handle_response(response)
  end

  defp interpreter_url do
    Application.get_env(:revix, :overpass, [])[:api_url]
    |> api_base()
    |> String.trim_trailing("/")
    |> with_interpreter_path()
  end

  defp api_base(nil), do: @default_api_url
  defp api_base(url), do: url |> String.trim() |> blank_to_default()

  defp blank_to_default(""), do: @default_api_url
  defp blank_to_default(url), do: url

  defp with_interpreter_path(url),
    do: String.replace_suffix(url, "/interpreter", "") <> "/interpreter"

  defp handle_response({:ok, %{status: 200, body: %{"remark" => remark, "elements" => []}}}),
    do: {:error, {:overpass_remark, remark}}

  defp handle_response({:ok, %{status: 200, body: %{"elements" => _} = body}}), do: {:ok, body}
  defp handle_response({:ok, %{status: 200}}), do: {:error, :unexpected_body}
  defp handle_response({:ok, %{status: status}}), do: {:error, {:http_error, status}}
  defp handle_response({:error, reason}), do: {:error, reason}

  defp log_response({:ok, %{status: 200, body: %{"remark" => remark}}}, prefix, ms) do
    Logger.warning("#{prefix} remark (#{ms}ms): #{remark}")
  end

  defp log_response({:ok, %{status: 200, body: %{"elements" => elements}}}, prefix, ms) do
    Logger.debug("#{prefix} #{length(elements)} elements (#{ms}ms)")
  end

  defp log_response({:ok, %{status: 200, body: body}}, prefix, ms) do
    Logger.warning("#{prefix} unexpected body (#{ms}ms): #{excerpt(body)}")
  end

  defp log_response({:ok, %{status: status, body: body} = response}, prefix, ms) do
    retry_after = Req.Response.get_header(response, "retry-after")

    Logger.warning(
      "#{prefix} HTTP #{status} (#{ms}ms)#{retry_after_note(retry_after)}: #{excerpt(body)}"
    )
  end

  defp log_response({:error, reason}, prefix, ms) do
    Logger.warning("#{prefix} transport error (#{ms}ms): #{inspect(reason)}")
  end

  defp retry_after_note([]), do: ""
  defp retry_after_note([value | _]), do: " retry-after=#{value}"

  defp excerpt(body) when is_binary(body) do
    body |> String.replace(~r/\s+/, " ") |> String.slice(0, @log_excerpt_length)
  end

  defp excerpt(body), do: body |> inspect() |> excerpt()

  defp parse_single_element(element) do
    name = get_in(element, ["tags", "name"])
    {lat, lon} = element_coordinates(element)

    if name && lat && lon do
      {:ok, %{name: name, lat: lat, lon: lon, address: parse_address(element["tags"])}}
    else
      {:error, :not_found}
    end
  end

  @doc """
  The postal address in an element's `addr:*` tags, keyed like the place's
  address fields. Only the fields OSM has are present.
  """
  def parse_address(tags) do
    %{
      street_address: street_address(tags),
      locality: first_tag(tags, ~w(addr:city addr:town addr:village addr:place)),
      region: first_tag(tags, ~w(addr:state addr:province)),
      postal_code: first_tag(tags, ~w(addr:postcode)),
      country_name: first_tag(tags, ~w(addr:country))
    }
    |> compact()
  end

  defp street_address(tags) do
    street_line(first_tag(tags, ~w(addr:housenumber)), first_tag(tags, ~w(addr:street)), tags)
  end

  defp street_line(_number, nil, tags), do: first_tag(tags, ~w(addr:full))
  defp street_line(nil, street, _tags), do: street
  defp street_line(number, street, _tags), do: "#{number} #{street}"

  @doc """
  The country, city, and (in the United States) state for a place, taken from
  the administrative boundaries enclosing it (the tags of admin_level 2, 4, and
  8 relations) and its own `addr:*` tags. A city needs a country and a
  secondary needs a city, as on `Revix.Places.Place`. Only the fields found
  are present.
  """
  def parse_situation(tags, boundaries) do
    tags = tags || %{}
    country = country_code(boundary_tag(boundaries, "2", "ISO3166-1:alpha2"), tags)
    city = first_tag(tags, ~w(addr:city)) || boundary_tag(boundaries, "8", "name")
    state = boundary_tag(boundaries, "4", "ISO3166-2")

    situation(country, city, us_state(country, state))
  end

  defp country_code(nil, tags), do: tags |> first_tag(~w(addr:country)) |> two_letter_code()
  defp country_code(code, _tags), do: two_letter_code(code)

  defp two_letter_code(nil), do: nil

  defp two_letter_code(code) do
    code = String.downcase(code)
    if code =~ ~r/\A[a-z]{2}\z/, do: code
  end

  defp us_state("us", "US-" <> state), do: String.downcase(state)
  defp us_state(_country, _state), do: nil

  defp situation(nil, _city, _secondary), do: %{}
  defp situation(country, nil, _secondary), do: %{country: country}

  defp situation(country, city, secondary),
    do: compact(%{country: country, city: city, secondary: secondary})

  defp boundary_tag(boundaries, level, key) do
    Enum.find_value(boundaries, fn tags -> tags["admin_level"] == level && present(tags[key]) end)
  end

  defp first_tag(tags, keys), do: Enum.find_value(keys, &present(tags[&1]))

  defp present(nil), do: nil
  defp present(value), do: value |> String.trim() |> empty_to_nil()

  defp compact(map), do: map |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()

  def parse_elements(%{"elements" => elements}, origin_lat, origin_lon) do
    boundaries = boundary_tags(elements)

    elements
    |> Enum.map(fn el -> parse_element(el, origin_lat, origin_lon, boundaries) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(& &1.distance)
  end

  def parse_elements(_, _, _), do: []

  # The search's boundaries enclose the search point, not each result, so a
  # result gets them only when its addr:city names the search point's city.
  defp boundaries_shared(tags, boundaries) do
    shared_city?(city_key(first_tag(tags, ~w(addr:city))), boundaries)
    |> shared_boundaries(boundaries)
  end

  defp shared_city?(nil, _boundaries), do: false

  defp shared_city?(city, boundaries),
    do: city == city_key(boundary_tag(boundaries, "8", "name"))

  defp shared_boundaries(true, boundaries), do: boundaries
  defp shared_boundaries(false, _boundaries), do: []

  defp city_key(nil), do: nil
  defp city_key(name), do: String.downcase(name)

  defp parse_element(el, origin_lat, origin_lon, boundaries) do
    name = get_in(el, ["tags", "name"])
    osm_type = osm_element_type(el["type"])
    {lat, lon} = element_coordinates(el)

    if name && lat && lon && osm_type do
      %{
        source: :osm,
        id: nil,
        name: name,
        preferred_name: preferred_name(el["tags"], name),
        lat: lat,
        lon: lon,
        distance: haversine(origin_lat, origin_lon, lat, lon),
        osm_type: osm_type,
        osm_id: el["id"],
        address: parse_address(el["tags"]),
        situation: parse_situation(el["tags"], boundaries_shared(el["tags"], boundaries))
      }
    end
  end

  defp osm_element_type(type), do: type |> OsmElementType.cast() |> ok_or_nil()

  defp ok_or_nil({:ok, value}), do: value
  defp ok_or_nil(:error), do: nil

  defp preferred_name(tags, name) do
    tags
    |> Map.get("name:#{name_language()}", tags["int_name"])
    |> distinct_name(name)
  end

  defp distinct_name(name, name), do: nil
  defp distinct_name(alternate, _name), do: alternate

  defp name_language, do: Application.get_env(:revix, :overpass, [])[:name_language] || "en"

  defp element_coordinates(%{"type" => "node", "lat" => lat, "lon" => lon}), do: {lat, lon}

  defp element_coordinates(%{"center" => %{"lat" => lat, "lon" => lon}}), do: {lat, lon}

  defp element_coordinates(_), do: {nil, nil}

  defp req_opts(kind) do
    version = Application.spec(:revix, :vsn) || "0"
    config = Application.get_env(:revix, :overpass, [])
    contact = config[:contact_url] || ""
    limits = limits(kind)

    [
      receive_timeout: limits[:receive_timeout],
      # Req 0.6+ no longer asks for or decompresses gzip by default; the
      # configured Overpass endpoint is trusted and its JSON responses are large.
      compressed: true,
      retry: :transient,
      max_retries: limits[:max_retries],
      headers: [{"user-agent", "revix/#{version} (#{contact})"}]
    ]
    |> maybe_put_retry_delay(config[:retry_delay])
    |> maybe_put_bearer_token(bearer_token(config))
  end

  defp maybe_put_retry_delay(opts, nil), do: opts
  defp maybe_put_retry_delay(opts, delay), do: Keyword.put(opts, :retry_delay, fn _ -> delay end)

  # The token is only sent to an explicitly configured endpoint, never to the
  # public default, so a missing OVERPASS_API_URL can't leak the credential.
  defp bearer_token(config),
    do: bearer_token(trim_to_nil(config[:api_url]), trim_to_nil(config[:bearer_token]))

  defp bearer_token(nil, _token), do: nil
  defp bearer_token(_api_url, nil), do: nil

  defp bearer_token(api_url, token),
    do: sendable_token(https?(api_url), visible_ascii?(token), token)

  defp sendable_token(false, _valid, _token) do
    Logger.warning("[overpass] bearer token not sent: OVERPASS_API_URL is not https")
    nil
  end

  defp sendable_token(true, false, _token) do
    Logger.warning("[overpass] bearer token not sent: it contains invalid characters")
    nil
  end

  defp sendable_token(true, true, token), do: token

  defp https?(url), do: String.downcase(URI.parse(url).scheme || "") == "https"

  # Mint rejects other characters and echoes the whole header value in its
  # error, which would then be logged, so a malformed token is never sent.
  defp visible_ascii?(token), do: String.match?(token, ~r/\A[\x21-\x7E]+\z/)

  defp trim_to_nil(nil), do: nil
  defp trim_to_nil(value), do: value |> String.trim() |> empty_to_nil()

  defp empty_to_nil(""), do: nil
  defp empty_to_nil(value), do: value

  defp maybe_put_bearer_token(opts, nil), do: opts

  defp maybe_put_bearer_token(opts, token) do
    headers = [{"authorization", "Bearer #{token}"} | opts[:headers]]
    Keyword.put(opts, :headers, headers)
  end

  defp haversine(lat1, lon1, lat2, lon2) do
    r = 6_371_000
    dlat = deg_to_rad(lat2 - lat1)
    dlon = deg_to_rad(lon2 - lon1)
    rlat1 = deg_to_rad(lat1)
    rlat2 = deg_to_rad(lat2)

    a = :math.sin(dlat / 2) ** 2 + :math.cos(rlat1) * :math.cos(rlat2) * :math.sin(dlon / 2) ** 2
    2 * r * :math.asin(:math.sqrt(a))
  end

  defp deg_to_rad(deg), do: deg * :math.pi() / 180
end
