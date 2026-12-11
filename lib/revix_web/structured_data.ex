defmodule RevixWeb.StructuredData do
  @moduledoc """
  Owns page metadata for search and sharing: Open Graph, Twitter cards, and
  JSON-LD.
  """

  use Gettext, backend: RevixWeb.Gettext

  alias Revix.Places.Place
  alias Revix.Snippet
  alias Revix.Uploaders.Image
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.ImageHelpers
  alias RevixWeb.TraceComponents

  @og_title_max 60
  @og_description_max 160
  @headline_max 110
  @text_max 5000

  def place_og(%Place{} = place) do
    [{"og:type", "place"}, {"og:url", CanonicalRoutes.place_url(place)}]
    |> maybe_append_og_title(place.name)
    |> maybe_append_og_description(place.content)
  end

  def checkin_og(%Revix.Entries.Entry{} = checkin) do
    [
      {"og:type", "article"},
      {"og:url", CanonicalRoutes.checkin_url(checkin)}
    ]
    |> maybe_append_og_title(checkin_name(checkin.place))
    |> maybe_append_og_description(checkin.content)
    |> append_og_image(checkin.entry_images)
  end

  def post_og(%Revix.Entries.Entry{} = post) do
    [{"og:type", "article"}, {"og:url", CanonicalRoutes.post_url(post)}]
    |> maybe_append_og_title(post.name)
    |> maybe_append_og_description(post.summary)
    |> append_og_image(post.entry_images)
  end

  def home_og(title, description) do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.home_url()}]
    |> maybe_append_og_title(title)
    |> maybe_append_og_description(description)
  end

  @doc """
  The description of an index page, naming the site by its configured title.
  Used for both the meta description and `og:description`.
  """
  def index_description(:places, site_title),
    do: gettext("Browse places on %{site}.", site: site_title)

  def index_description(:checkins, site_title),
    do: gettext("Recent check-ins on %{site}.", site: site_title)

  def index_description(:posts, site_title),
    do: gettext("Posts from the %{site} community.", site: site_title)

  def index_description(:traces, site_title),
    do: gettext("GPS traces recorded on %{site}.", site: site_title)

  def places_index_og(site_title) do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.places_index_url()}]
    |> maybe_append_og_title(gettext("Places"))
    |> maybe_append_og_description(index_description(:places, site_title))
  end

  def checkins_index_og(site_title) do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.checkins_index_url()}]
    |> maybe_append_og_title(gettext("Check-ins"))
    |> maybe_append_og_description(index_description(:checkins, site_title))
  end

  def posts_index_og(site_title) do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.posts_index_url()}]
    |> maybe_append_og_title(gettext("Posts"))
    |> maybe_append_og_description(index_description(:posts, site_title))
  end

  def trace_og(%Revix.Traces.Trace{} = trace) do
    [{"og:type", "article"}, {"og:url", CanonicalRoutes.trace_url(trace)}]
    |> maybe_append_og_title(trace.name)
    |> maybe_append_og_description(trace_description(trace))
  end

  def trace_description(%Revix.Traces.Trace{} = trace) do
    day = Calendar.strftime(trace.starts_at_local, "%Y-%m-%d")

    trace_sentence(distance(trace.distance_meters), author_name(trace.author), day)
  end

  defp distance(meters) when meters == 0, do: nil
  defp distance(meters), do: TraceComponents.format_distance(meters)

  defp trace_sentence(nil, nil, day), do: gettext("A trace recorded on %{day}.", day: day)

  defp trace_sentence(distance, nil, day),
    do: gettext("A %{distance} trace recorded on %{day}.", distance: distance, day: day)

  defp trace_sentence(nil, name, day),
    do: gettext("A trace recorded by %{name} on %{day}.", name: name, day: day)

  defp trace_sentence(distance, name, day),
    do:
      gettext("A %{distance} trace recorded by %{name} on %{day}.",
        distance: distance,
        name: name,
        day: day
      )

  def traces_index_og(site_title) do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.traces_index_url()}]
    |> maybe_append_og_title(gettext("Traces"))
    |> maybe_append_og_description(index_description(:traces, site_title))
  end

  def credits_og do
    [{"og:type", "website"}, {"og:url", CanonicalRoutes.credits_url()}]
    |> maybe_append_og_title(gettext("Credits"))
    |> maybe_append_og_description(gettext("Version and system diagnostics for Revix."))
  end

  def person_og(%Revix.People.Person{} = person) do
    name = person.display_name || person.username

    [{"og:type", "profile"}, {"og:url", CanonicalRoutes.person_url(person)}]
    |> maybe_append_og_title(name)
    |> maybe_append("og:image", CanonicalRoutes.avatar_url(person))
  end

  def twitter_card(og_tags) do
    title = og_value(og_tags, "og:title")
    description = og_value(og_tags, "og:description")
    image = og_value(og_tags, "og:image")
    card_type = if image, do: "summary_large_image", else: "summary"

    [{"twitter:card", card_type}]
    |> maybe_append("twitter:title", title)
    |> maybe_append("twitter:description", description)
    |> maybe_append("twitter:image", image)
  end

  def person_json_ld(%Revix.People.Person{} = person) do
    name = person.display_name || person.username

    %{
      "@context" => "https://schema.org",
      "@type" => "ProfilePage",
      "mainEntity" =>
        %{"@type" => "Person", "name" => name, "url" => CanonicalRoutes.person_url(person)}
        |> maybe_put("image", CanonicalRoutes.avatar_url(person))
        |> maybe_put("alternateName", handle(person.username))
        |> maybe_put("description", plain_text(person.summary))
    }
  end

  defp handle(nil), do: nil
  defp handle(username), do: "@#{username}"

  # A bare Place earns no Google rich result; the page's breadcrumb does.
  def place_json_ld(%Place{} = place) do
    %{
      "@context" => "https://schema.org",
      "@type" => "WebPage",
      "name" => place.name,
      "url" => place.url,
      "mainEntity" => place |> place_node() |> maybe_put("description", place_description(place)),
      "breadcrumb" => place_breadcrumb(place.name, place.url)
    }
  end

  defp place_breadcrumb(name, url) do
    %{
      "@type" => "BreadcrumbList",
      "itemListElement" => [
        list_item(1, gettext("Places"), CanonicalRoutes.places_index_url()),
        list_item(2, name, url)
      ]
    }
  end

  defp list_item(position, name, item),
    do: %{"@type" => "ListItem", "position" => position, "name" => name, "item" => item}

  # A checkin is a post about being somewhere, not an event others can
  # attend, so it is a SocialMediaPosting rather than an Event.
  def checkin_json_ld(%Revix.Entries.Entry{published_at_utc: nil}), do: nil

  def checkin_json_ld(%Revix.Entries.Entry{} = checkin) do
    url = CanonicalRoutes.checkin_url(checkin)

    %{
      "@context" => "https://schema.org",
      "@type" => "SocialMediaPosting",
      "headline" => checkin_name(checkin.place),
      "datePublished" => DateTime.to_iso8601(checkin.published_at_utc),
      "url" => url,
      "mainEntityOfPage" => url
    }
    |> maybe_put("dateModified", iso8601(checkin.modified_at_utc))
    |> maybe_put("text", plain_text(checkin.content))
    |> maybe_put("author", author_person(checkin.author))
    |> maybe_put("contentLocation", place_location(checkin.place))
    |> maybe_put("image", image_urls(checkin.entry_images))
  end

  def home_json_ld(title, description) do
    %{
      "@context" => "https://schema.org",
      "@type" => "WebSite",
      "name" => title,
      "url" => CanonicalRoutes.home_url()
    }
    |> maybe_put("description", description)
  end

  def post_json_ld(%Revix.Entries.Entry{published_at_utc: nil}), do: nil

  def post_json_ld(%Revix.Entries.Entry{} = post) do
    url = CanonicalRoutes.post_url(post)

    %{
      "@context" => "https://schema.org",
      "@type" => "BlogPosting",
      "datePublished" => DateTime.to_iso8601(post.published_at_utc),
      "url" => url,
      "mainEntityOfPage" => url
    }
    |> maybe_put("headline", headline(post.name))
    |> maybe_put("dateModified", iso8601(post.modified_at_utc))
    |> maybe_put("image", image_urls(post.entry_images))
    |> maybe_put("author", author_person(post.author))
    |> maybe_put("description", post.summary)
    |> maybe_put("contentLocation", post_locations(post.entry_places))
  end

  defp geo_coordinates(%Geo.Point{coordinates: {lon, lat}}) do
    %{"@type" => "GeoCoordinates", "latitude" => lat, "longitude" => lon}
  end

  defp geo_coordinates(_), do: nil

  defp place_location(%Place{} = place), do: place_node(place)

  defp place_location(nil), do: nil

  # `@id` is the place's URI, so a place page and every entry naming the
  # place describe one entity.
  defp place_node(%Place{} = place) do
    %{"@type" => "Place", "name" => place.name}
    |> maybe_put("@id", place.uri)
    |> maybe_put("url", place.url)
    |> maybe_put("geo", geo_coordinates(place.coordinates))
    |> maybe_put("address", postal_address(place))
    |> maybe_put("sameAs", osm_url(place))
  end

  @postal_address_keys [
    street_address: "streetAddress",
    locality: "addressLocality",
    region: "addressRegion",
    postal_code: "postalCode",
    country_name: "addressCountry"
  ]

  defp postal_address(%Place{} = place) do
    @postal_address_keys
    |> Enum.reduce(%{}, fn {field, key}, acc -> maybe_put(acc, key, Map.get(place, field)) end)
    |> typed_address()
  end

  defp typed_address(address) when map_size(address) == 0, do: nil
  defp typed_address(address), do: Map.put(address, "@type", "PostalAddress")

  defp image_urls([]), do: nil
  defp image_urls(entry_images), do: Enum.map(entry_images, &large_image_url/1)

  defp large_image_url(ei), do: Image.public_url(ei.image, :large)

  # Markdown content as plain paragraph text, for a schema.org `text`.
  defp plain_text(content), do: Snippet.snippify(content, @text_max)

  # A post title is plain text, not Markdown, so it is cut at a word rather
  # than run through Snippet, which would rewrite "1. Intro" as "Intro".
  defp headline(nil), do: nil
  defp headline(name), do: fit_headline(name, String.length(name) <= @headline_max)

  defp fit_headline(name, true), do: name

  defp fit_headline(name, false) do
    name |> String.split() |> take_words(@headline_max - 4) |> ellipsize(name)
  end

  defp take_words(words, max) do
    Enum.reduce_while(words, "", fn word, acc ->
      next = join_word(acc, word)
      word_step(String.length(next) <= max, next, acc)
    end)
  end

  defp join_word("", word), do: word
  defp join_word(acc, word), do: acc <> " " <> word

  defp word_step(true, next, _acc), do: {:cont, next}
  defp word_step(false, _next, acc), do: {:halt, acc}

  # A first word too long to fit is cut mid-word instead of leaving only "...".
  defp ellipsize("", name), do: String.slice(name, 0, @headline_max - 4) <> " ..."
  defp ellipsize(words, _name), do: words <> " ..."

  defp iso8601(nil), do: nil
  defp iso8601(datetime), do: DateTime.to_iso8601(datetime)

  defp post_locations([]), do: nil

  defp post_locations(entry_places) do
    Enum.map(entry_places, fn ep -> place_location(ep.place) end)
  end

  def checkin_name(%Place{name: name}), do: gettext("Check-in at %{name}", name: name)
  def checkin_name(nil), do: gettext("Check-in")

  def place_description(%Place{} = place),
    do: blank_to_nil(truncate_og_value(place.content, @og_description_max))

  def checkin_description(%Revix.Entries.Entry{} = checkin),
    do: blank_to_nil(truncate_og_value(checkin.content, @og_description_max))

  def post_description(%Revix.Entries.Entry{} = post),
    do: blank_to_nil(truncate_og_value(post.summary, @og_description_max))

  defp author_person(author), do: author |> author_name() |> person_ref(author)

  defp person_ref(nil, _author), do: nil

  defp person_ref(name, author),
    do: maybe_put(%{"@type" => "Person", "name" => name}, "url", author.url)

  defp author_name(%{display_name: name}) when is_binary(name) and name != "", do: name
  defp author_name(%{username: name}) when is_binary(name) and name != "", do: name
  defp author_name(_author), do: nil

  defp osm_url(%Place{osm_type: osm_type, osm_id: osm_id})
       when not is_nil(osm_type) and not is_nil(osm_id) do
    "https://www.openstreetmap.org/#{osm_type}/#{osm_id}"
  end

  defp osm_url(_), do: nil

  defp append_og_image(list, []), do: list

  defp append_og_image(list, [ei | _]) do
    (list ++ [{"og:image", large_image_url(ei)}])
    |> append_og_image_size(ImageHelpers.dimension_attrs(ei.image, :large))
  end

  # Dimensions are captured after upload, so they may not exist yet.
  defp append_og_image_size(list, width: width, height: height) do
    list ++ [{"og:image:width", to_string(width)}, {"og:image:height", to_string(height)}]
  end

  defp append_og_image_size(list, []), do: list

  defp maybe_append(list, _key, nil), do: list
  defp maybe_append(list, _key, ""), do: list
  defp maybe_append(list, key, value), do: list ++ [{key, value}]

  defp og_value(og_tags, key) do
    case List.keyfind(og_tags, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  defp maybe_append_og_title(list, value),
    do: maybe_append_og_value(list, "og:title", value, @og_title_max)

  defp maybe_append_og_description(list, value),
    do: maybe_append_og_value(list, "og:description", value, @og_description_max)

  defp maybe_append_og_value(list, key, value, max) do
    maybe_append(list, key, truncate_og_value(value, max))
  end

  defp truncate_og_value(value, max) do
    truncated = Snippet.snippify(value, max)
    fit_og_value(truncated, value, max)
  end

  defp fit_og_value(truncated, value, max)
       when is_binary(truncated) and is_integer(max) and max > 4 do
    if String.length(truncated) <= max do
      truncated
    else
      Snippet.snippify(value, max - 4)
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
