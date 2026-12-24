defmodule Revix.Places do
  @moduledoc """
  Owns places: local ones (search, creation, editing, merging) and remote ones
  stored from federation. A place edit also rebuilds its check-ins' URLs.
  """

  import Ecto.Query
  import Geo.PostGIS
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.Likes.Like
  alias Revix.People.Person
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Traces.Waypoint

  @doc """
  Returns listed local places, ordered by name.

  A place is listed when it has at least one local, published,
  non-tombstoned checkin or post, or a trace waypoint linked to it.
  Unlisted places stay reachable by URL and through place search, but are
  left out of lists.
  """
  def get_local_places do
    from(p in Place, as: :place, where: p.origin == :local, order_by: p.name)
    |> listed()
    |> Repo.all()
  end

  def get_local_places_for_sitemap do
    from(p in Place, as: :place, where: p.origin == :local, order_by: [desc: p.inserted_at])
    |> listed()
    |> Repo.all()
  end

  def search_local_places(query) when is_binary(query) do
    pattern = "%#{query}%"

    Repo.all(
      from(p in Place,
        where: p.origin == :local and ilike(p.name, ^pattern),
        order_by: p.name,
        limit: 10
      )
    )
  end

  @doc """
  Returns the local places on a person's map: those of their checkins and
  posts, and those linked from waypoints on their traces.

  Tombstoned entries never count, and an entry counts only if `scope` may see
  it. Unpublished entries count only when `scope` is the person's own, so
  drafts show on their map to them alone. Each place is returned at most once.
  """
  def get_places_for_person(%Person{uri: uri}, scope) do
    own? = match?(%Scope{person: %{uri: ^uri}}, scope)

    checkins =
      from(e in Entry,
        where: e.place_uri == parent_as(:place).uri and e.type == :checkin,
        where: e.origin == :local and e.author_uri == ^uri
      )
      |> visible_to(own?)
      |> Revix.Entries.Query.audience(scope)

    posts =
      from(e in Entry,
        join: ep in EntryPlace,
        on: e.uri == ep.entry_uri,
        where: ep.place_uri == parent_as(:place).uri and e.type == :post,
        where: e.origin == :local and e.author_uri == ^uri
      )
      |> visible_to(own?)
      |> Revix.Entries.Query.audience(scope)

    waypoints =
      from(w in Waypoint,
        join: t in assoc(w, :trace),
        where: w.place_uri == parent_as(:place).uri and t.author_uri == ^uri
      )

    from(p in Place, as: :place, where: p.origin == :local)
    |> where([], exists(checkins) or exists(posts) or exists(waypoints))
    |> Repo.all()
  end

  # Tombstoned entries never count; drafts count only on the author's own map.
  defp visible_to(query, true), do: where(query, [e], is_nil(e.tombstoned_at))

  defp visible_to(query, false),
    do: where(query, [e], is_nil(e.tombstoned_at) and not is_nil(e.published_at_utc))

  def get_local_places_near(%Place{} = place, opts \\ []) do
    limit = Keyword.get(opts, :limit, 20)
    radius = Keyword.get(opts, :radius, 20_000)
    include_unlisted = Keyword.get(opts, :include_unlisted, false)

    places =
      from(p in Place,
        as: :place,
        where: p.origin == :local,
        where: p.id != ^place.id,
        where: st_dwithin_in_meters(p.coordinates, ^place.coordinates, ^radius),
        order_by: st_distance(p.coordinates, ^place.coordinates),
        select: %{place: p, distance: st_distance(p.coordinates, ^place.coordinates)}
      )
      |> limit(^limit)
      |> maybe_listed(include_unlisted)
      |> Repo.all()

    places
  end

  defp maybe_listed(query, true), do: query
  defp maybe_listed(query, false), do: listed(query)

  # Listings are the same for everyone, so only public entries list a place.
  defp listed(query) do
    checkins =
      from(e in Entry,
        where: e.place_uri == parent_as(:place).uri and e.type == :checkin,
        where: e.origin == :local and e.visibility == :public,
        where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at)
      )

    posts =
      from(ep in EntryPlace,
        join: e in Entry,
        on: e.uri == ep.entry_uri,
        where: ep.place_uri == parent_as(:place).uri and e.type == :post,
        where: e.origin == :local and e.visibility == :public,
        where: not is_nil(e.published_at_utc) and is_nil(e.tombstoned_at)
      )

    waypoints = from(w in Waypoint, where: w.place_uri == parent_as(:place).uri)

    where(query, [], exists(checkins) or exists(posts) or exists(waypoints))
  end

  def get_local_place(id) do
    place_ok_or_not_found(Repo.get_by(Place, id: id, origin: :local))
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def change_place(attrs \\ %{}) do
    Place.create_changeset(%Place{}, attrs)
  end

  @doc """
  The changeset for a new local place: name, coordinates, OSM link, postal
  address, and its country, city, and secondary area. The new-place form validates with this and
  `create_local_place/3` saves with it, so what the form checks is what is saved.
  """
  def change_new_place(place \\ %Place{}, attrs) do
    place
    |> Place.create_changeset(attrs)
    |> Place.address_changeset(attrs)
    |> Place.update_situation_changeset(attrs)
  end

  @doc """
  The changeset for editing a local place: everything `change_new_place/2`
  covers, plus the slug. The edit form validates with this and
  `update_local_place/6` saves with it.
  """
  def change_place_update(%Place{} = place, attrs) do
    place
    |> change_new_place(attrs)
    |> Place.update_slug_changeset(attrs)
  end

  @doc """
  Form params updated from an OpenStreetMap element (see
  `Revix.Overpass.fetch_element/2`) or search result: its name and
  coordinates replace the form's; its address, when it has one, replaces the
  form's whole address, so no part of an earlier one is left behind; and its
  country, city, and secondary fill only the ones left blank, so a
  hand-picked URL part is kept.
  """
  def merge_osm_sync(params, osm) do
    params
    |> Map.merge(%{"name" => osm.name, "latitude" => osm.lat, "longitude" => osm.lon})
    |> merge_address(Map.get(osm, :address, %{}))
    |> Map.merge(string_keys(Map.get(osm, :situation, %{})), &keep_present/3)
  end

  defp merge_address(params, address) when map_size(address) == 0, do: params

  defp merge_address(params, address) do
    blank = Map.new(Place.address_fields(), &{to_string(&1), ""})
    Map.merge(params, Map.merge(blank, string_keys(address)))
  end

  defp string_keys(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)

  defp keep_present(_key, "", osm_value), do: osm_value
  defp keep_present(_key, nil, osm_value), do: osm_value
  defp keep_present(_key, form_value, _osm_value), do: form_value

  def change_place_for_edit(%Place{} = place) do
    {lon, lat} = place.coordinates.coordinates

    attrs = %{
      "name" => place.name,
      "latitude" => lat,
      "longitude" => lon,
      "osm_type" => place.osm_type && to_string(place.osm_type),
      "osm_id" => place.osm_id,
      "slug" => place.slug,
      "country" => place.country,
      "city" => place.city,
      "secondary" => place.secondary
    }

    change_place_update(place, attrs)
  end

  def update_local_place(
        %Place{} = place,
        attrs,
        place_uri_fn,
        place_url_fn,
        checkin_uri_fn,
        checkin_url_fn
      ) do
    changeset = change_place_update(place, attrs)

    if changeset.valid? do
      new_slug = Ecto.Changeset.get_field(changeset, :slug)
      new_country = Ecto.Changeset.get_field(changeset, :country)
      new_city = Ecto.Changeset.get_field(changeset, :city)
      new_secondary = Ecto.Changeset.get_field(changeset, :secondary)

      place_pseudo = %{
        id: place.id,
        slug: new_slug,
        country: new_country,
        city: new_city,
        secondary: new_secondary
      }

      new_uri = place_uri_fn.(place_pseudo)
      new_url = place_url_fn.(place_pseudo)

      changeset =
        changeset
        |> Ecto.Changeset.put_change(:uri, new_uri)
        |> Ecto.Changeset.put_change(:url, new_url)

      save_local_place(changeset, checkin_uri_fn, checkin_url_fn)
    else
      Repo.update(changeset)
    end
  end

  @doc "Saves a place edit and updates its check-ins in the same transaction."
  def save_local_place(
        %Ecto.Changeset{data: %Place{} = previous} = changeset,
        checkin_uri_fn,
        checkin_url_fn
      ) do
    Repo.transact(fn ->
      with {:ok, updated} <- Repo.update(changeset) do
        rebuild_entry_urls(
          previous,
          Map.take(updated, [:slug, :country, :city, :secondary]),
          updated,
          updated.uri != previous.uri,
          updated.url != previous.url,
          checkin_uri_fn,
          checkin_url_fn
        )

        {:ok, updated}
      end
    end)
  end

  defp rebuild_entry_urls(
         place,
         place_fields,
         updated_place,
         place_uri_changed,
         place_url_changed,
         checkin_uri_fn,
         checkin_url_fn
       ) do
    checkins =
      Repo.all(
        from(e in Entry,
          where: e.place_uri == ^place.uri and e.origin == :local and e.type == :checkin,
          select: %{id: e.id, uri: e.uri, url: e.url}
        )
      )

    if place_uri_changed do
      Repo.update_all(
        from(e in Entry,
          where: e.place_uri == ^place.uri and e.origin == :local and e.type == :checkin
        ),
        set: [place_uri: updated_place.uri]
      )
    end

    if place_url_changed do
      Enum.each(
        checkins,
        &rebuild_checkin_urls(&1, place_fields, updated_place, checkin_uri_fn, checkin_url_fn)
      )
    end
  end

  defp rebuild_checkin_urls(checkin, place_fields, updated_place, checkin_uri_fn, checkin_url_fn) do
    checkin_pseudo = %{id: checkin.id, place: place_fields}
    new_checkin_uri = checkin_uri_fn.(checkin_pseudo)
    new_checkin_url = checkin_url_fn.(checkin_pseudo)

    Repo.update_all(
      from(e in Entry, where: e.id == ^checkin.id),
      set: [
        uri: new_checkin_uri,
        url: new_checkin_url,
        updated_at: updated_place.updated_at
      ]
    )

    maybe_cascade_checkin_uri(checkin.uri, new_checkin_uri)
  end

  defp maybe_cascade_checkin_uri(uri, uri), do: :ok
  defp maybe_cascade_checkin_uri(old_uri, new_uri), do: cascade_checkin_uri(old_uri, new_uri)

  defp cascade_checkin_uri(old_uri, new_uri) do
    Repo.update_all(
      from(e in Entry, where: e.origin == :local and e.in_reply_to_uri == ^old_uri),
      set: [in_reply_to_uri: new_uri]
    )

    Repo.update_all(
      from(l in Like, where: l.origin == :local and l.object_uri == ^old_uri),
      set: [object_uri: new_uri]
    )

    Repo.update_all(
      from(ep in EntryPerson, where: ep.entry_uri == ^old_uri),
      set: [entry_uri: new_uri]
    )
  end

  def unlink_place_osm(%Place{} = place) do
    place |> Ecto.Changeset.change(osm_type: nil, osm_id: nil) |> Repo.update()
  end

  @doc """
  Creates a local place. `uri_fn` gets its id; `url_fn` gets its id, slug,
  country, secondary, and city, so the stored URL is the canonical one.
  """
  def create_local_place(attrs, uri_fn, url_fn) do
    id = Base58Id.autogenerate()

    %Place{id: id, origin: :local, uri: uri_fn.(id)}
    |> change_new_place(attrs)
    |> put_canonical_url(url_fn)
    |> Repo.insert()
  end

  @doc """
  Puts the place's canonical URL on `changeset`: `url_fn` gets its id, slug,
  country, secondary, and city.
  """
  def put_canonical_url(changeset, url_fn) do
    fields =
      Map.new(~w(id slug country secondary city)a, &{&1, Ecto.Changeset.get_field(changeset, &1)})

    Ecto.Changeset.put_change(changeset, :url, url_fn.(fields))
  end

  def upsert_remote_place(attrs) do
    case Repo.get_by(Place, uri: attrs.uri) do
      nil ->
        %Place{origin: :remote, uri: attrs.uri, url: attrs[:url] || attrs.uri}
        |> Place.create_changeset(attrs)
        |> Repo.insert()

      existing ->
        {:ok, existing}
    end
  end

  @doc """
  Turns a nearby-place result (`search_nearby_db/3`, `search_nearby_osm/3`)
  into a local place: a database result's own place, or for an OpenStreetMap
  result the local place linked to that element, else a new one created from
  it with its address, country, city and secondary.
  """
  def resolve_nearby_result(%{source: :db, id: id}, _uri_fn, _url_fn), do: get_local_place(id)

  def resolve_nearby_result(%{source: :osm} = result, uri_fn, url_fn) do
    result.osm_type
    |> get_local_place_by_osm(result.osm_id)
    |> existing_or_create(result, uri_fn, url_fn)
  end

  defp existing_or_create(%Place{} = place, _result, _uri_fn, _url_fn), do: {:ok, place}

  defp existing_or_create(nil, result, uri_fn, url_fn) do
    %{"osm_type" => to_string(result.osm_type), "osm_id" => to_string(result.osm_id)}
    |> merge_osm_sync(result)
    |> create_local_place(uri_fn, url_fn)
  end

  def get_local_place_by_osm(osm_type, osm_id) when is_atom(osm_type) and is_integer(osm_id) do
    Repo.one(
      from(p in Place,
        where: p.origin == :local and p.osm_type == ^osm_type and p.osm_id == ^osm_id
      )
    )
  end

  @doc """
  Returns the nearest local DB places within the search radius, at most
  `:nearby_result_limit`, synchronously. Use this for an immediate partial
  result while OSM is fetched async.
  """
  def search_nearby_db(lat, lon, accuracy) when is_float(lat) and is_float(lon) do
    radius = nearby_radius(accuracy)
    point = %Geo.Point{coordinates: {lon, lat}, srid: 4326}

    db_places =
      from(p in Place,
        where: p.origin == :local,
        where: st_dwithin_in_meters(p.coordinates, ^point, ^radius),
        order_by: st_distance(p.coordinates, ^point),
        select: %{
          place: p,
          distance: st_distance_in_meters(p.coordinates, ^point)
        },
        limit: ^nearby_config(:nearby_result_limit, 20)
      )
      |> Repo.all()

    Enum.map(db_places, fn %{place: p, distance: d} ->
      {p_lon, p_lat} = p.coordinates.coordinates

      %{
        source: :db,
        id: p.id,
        name: p.name,
        preferred_name: nil,
        lat: p_lat,
        lon: p_lon,
        distance: d,
        osm_type: p.osm_type,
        osm_id: p.osm_id
      }
    end)
  end

  @doc """
  Returns `{:ok, results}` with OSM places near the given coordinates, or
  `{:error, :osm_unavailable}` when Overpass fails. Blocks on the Overpass
  HTTP call; `Revix.Overpass` logs the failure cause.
  """
  def search_nearby_osm(lat, lon, accuracy) do
    lat |> Revix.Overpass.search_nearby(lon, nearby_radius(accuracy)) |> osm_search_result()
  end

  # 100 m past the accuracy, at least 200 m, at most `:nearby_max_radius`.
  defp nearby_radius(accuracy),
    do: min(max(100, round(accuracy)) + 100, nearby_config(:nearby_max_radius, 1_000))

  defp nearby_config(key, default), do: Application.get_env(:revix, :places)[key] || default

  defp osm_search_result({:ok, results}), do: {:ok, results}
  defp osm_search_result({:error, _reason}), do: {:error, :osm_unavailable}

  @doc """
  Merges DB and OSM results, deduplicating OSM entries that already exist locally.

  DB places come first, so an existing place is never pushed down or past the
  result limit by an unimported OSM entry; each group is sorted by distance.
  """
  def merge_place_results(db_results, osm_results) do
    merge_results(db_results, osm_results) |> Enum.take(nearby_config(:nearby_result_limit, 20))
  end

  defp merge_results(db_results, osm_results) do
    db_osm_keys =
      db_results
      |> Enum.filter(fn r -> r.osm_type && r.osm_id end)
      |> MapSet.new(fn r -> {r.osm_type, r.osm_id} end)

    deduplicated_osm =
      Enum.reject(osm_results, fn r ->
        r.osm_type && r.osm_id && MapSet.member?(db_osm_keys, {r.osm_type, r.osm_id})
      end)

    Enum.sort_by(db_results, & &1.distance) ++ Enum.sort_by(deduplicated_osm, & &1.distance)
  end

  @doc """
  Merges one or more source places into `target`.

  All checkins (`entries.place_uri`), post-place associations
  (`entry_places.place_uri`), and trace waypoints (`waypoints.place_uri`)
  that reference any source place are reassigned to `target`. Source places
  are then deleted.

  Returns `{:ok, {checkin_count, post_place_count, waypoint_count}}` where the counts
  reflect the number of rows updated. Returns `{:error, :invalid_sources}`
  when `source_ids` is empty, contains the target's own ID, or contains
  an ID that does not correspond to a local place.
  """
  def merge_into(%Place{} = target, source_ids) when is_list(source_ids) do
    with {:ok, sources} <- fetch_valid_sources(target, source_ids) do
      source_uris = Enum.map(sources, & &1.uri)

      Repo.transact(fn ->
        {checkin_count, _} =
          Repo.update_all(
            from(e in Entry, where: e.place_uri in ^source_uris),
            set: [place_uri: target.uri]
          )

        {post_place_count, _deleted} = reassign_entry_places(source_uris, target.uri)

        {waypoint_count, _} =
          Repo.update_all(
            from(w in Waypoint, where: w.place_uri in ^source_uris),
            set: [place_uri: target.uri]
          )

        Repo.delete_all(from(p in Place, where: p.id in ^source_ids))

        {:ok, {checkin_count, post_place_count, waypoint_count}}
      end)
    end
  end

  defp fetch_valid_sources(%Place{id: target_id}, source_ids) do
    all_valid_format =
      Enum.all?(source_ids, fn id ->
        match?({:ok, _}, Base58Id.cast(id))
      end)

    if Enum.empty?(source_ids) or Enum.any?(source_ids, &(&1 == target_id)) or
         not all_valid_format do
      {:error, :invalid_sources}
    else
      sources = Repo.all(from(p in Place, where: p.id in ^source_ids and p.origin == :local))

      if length(sources) == length(source_ids) do
        {:ok, sources}
      else
        {:error, :invalid_sources}
      end
    end
  end

  defp reassign_entry_places(source_uris, target_uri) do
    affected =
      Repo.all(
        from(ep in EntryPlace,
          where: ep.place_uri in ^source_uris,
          select: ep.entry_uri
        )
      )

    existing_target_entry_uris =
      MapSet.new(
        Repo.all(
          from(ep in EntryPlace,
            where: ep.place_uri == ^target_uri and ep.entry_uri in ^affected,
            select: ep.entry_uri
          )
        )
      )

    to_insert =
      affected
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(existing_target_entry_uris, &1))
      |> Enum.map(fn entry_uri ->
        now = DateTime.utc_now(:second)

        %{
          id: Base58Id.autogenerate(),
          entry_uri: entry_uri,
          place_uri: target_uri,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(EntryPlace, to_insert, on_conflict: :nothing)

    {deleted, _} =
      Repo.delete_all(from(ep in EntryPlace, where: ep.place_uri in ^source_uris))

    {length(to_insert), deleted}
  end

  defp place_ok_or_not_found(%Place{} = place), do: {:ok, place}

  defp place_ok_or_not_found(nil), do: {:error, :not_found}
end
