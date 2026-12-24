defmodule Revix.Entries.References do
  @moduledoc """
  Checks what a request to write an entry names by id or by name: a local
  place, local places, the writer's own images, a local person, a live local
  entry, and tag names. Shared by `Revix.Imports` and `Revix.AppEntries`.

  Lists hold at most `max/0` items. Errors: `{:invalid_ids, field}`,
  `{:too_many_ids, field, max}`, `{:missing, :place | :image | :person |
  :entry, id}` for the first id not found, `:invalid_tags`, `{:invalid_tag, name}` and
  `{:too_many_tags, max}`.
  """

  import Ecto.Query

  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.Media.Image
  alias Revix.People.Person
  alias Revix.Places.Place
  alias Revix.Repo
  alias Revix.Tags.Tag

  @max 64

  def max, do: @max

  @doc "The local place `id` names."
  def place(id), do: fetch_ref(:place, id, &local_place/1)

  @doc "The local person `id` names."
  def person(id), do: fetch_ref(:person, id, &Repo.get_by(Person, id: &1, origin: :local))

  @doc "The local entry `id` names, unless deleted."
  def live_entry(id), do: fetch_ref(:entry, id, &live_local_entry/1)

  @doc "The local places `ids` name, in order, once each."
  def places(ids), do: fetch_refs(:place_ids, ids, &local_places/1)

  @doc """
  The scope's images `ids` name, in order, once each. Inside a transaction
  they stay locked against deletion until it ends.
  """
  def images(ids, scope), do: fetch_refs(:image_ids, ids, &owned_images(&1, scope))

  @doc """
  Usable tag names, trimmed of nothing: names sharing a slug or hashtag
  count once toward the limit.
  """
  def tag_names(names) when is_list(names),
    do: names |> Enum.all?(&is_binary/1) |> string_tag_names(names)

  def tag_names(_names), do: {:error, :invalid_tags}

  defp string_tag_names(true, names),
    do: names |> Enum.find(&(not usable_tag_name?(String.trim(&1)))) |> usable_tag_names(names)

  defp string_tag_names(false, _names), do: {:error, :invalid_tags}

  # Names matching one tag, by slug or by hashtag, count once.
  defp usable_tag_names(nil, names) do
    names
    |> Enum.uniq_by(&Tag.slugify/1)
    |> Enum.uniq_by(&(Tag.hashtag_key(&1) || {:slug, Tag.slugify(&1)}))
    |> within_tag_limit()
  end

  defp usable_tag_names(unusable, _names), do: unusable |> String.trim() |> unusable_tag_name()

  defp within_tag_limit(names) when length(names) > @max,
    do: {:error, {:too_many_tags, @max}}

  defp within_tag_limit(names), do: {:ok, names}

  # A tag needs a slug, and a blank name has none. Postgres refuses NUL.
  defp usable_tag_name?(name),
    do:
      String.length(name) <= Tag.name_max() and Tag.slugify(name) != "" and
        not String.match?(name, ~r/\p{Cc}/u)

  defp unusable_tag_name(""), do: {:error, :invalid_tags}
  defp unusable_tag_name(name), do: {:error, {:invalid_tag, name}}

  defp fetch_refs(_field, ids, _fetch) when ids in [nil, []], do: {:ok, []}

  defp fetch_refs(field, ids, fetch) when is_list(ids) do
    {within_limit, remaining} = Enum.split(ids, @max)

    case remaining do
      [] -> load_refs(field, Enum.uniq(within_limit), fetch)
      _ -> {:error, {:too_many_ids, field, @max}}
    end
  end

  defp fetch_refs(field, _ids, _fetch), do: {:error, {:invalid_ids, field}}

  defp load_refs(field, ids, fetch) do
    valid_ids = Enum.filter(ids, &match?({:ok, _}, Base58Id.cast(&1)))
    refs = Map.new(fetch.(valid_ids), &{&1.id, &1})
    kind = if field == :place_ids, do: :place, else: :image

    case Enum.find_index(ids, &(not Map.has_key?(refs, &1))) do
      nil -> {:ok, Enum.map(ids, &Map.fetch!(refs, &1))}
      index -> {:error, {:missing, kind, Enum.at(ids, index)}}
    end
  end

  defp fetch_ref(kind, id, fetch) do
    with {:ok, valid} <- Base58Id.cast(id),
         %{} = found <- fetch.(valid) do
      {:ok, found}
    else
      _ -> {:error, {:missing, kind, id}}
    end
  end

  defp local_place(id), do: Repo.get_by(Place, id: id, origin: :local)

  defp live_local_entry(id) do
    Repo.one(
      from e in Entry, where: e.id == ^id and e.origin == :local and is_nil(e.tombstoned_at)
    )
  end

  defp local_places(ids) do
    Repo.all(from p in Place, where: p.id in ^ids and p.origin == :local)
  end

  defp owned_images(ids, scope) do
    Repo.all(
      from i in Image,
        where: i.id in ^ids and i.author_uri == ^scope.person.uri,
        order_by: i.id,
        lock: "FOR KEY SHARE"
    )
  end
end
