defmodule Revix.EntryPlaces do
  @moduledoc """
  Owns the places a post is about. A check-in's own place is its `place_uri`.
  """

  import Ecto.Query
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.EntryRevisions
  alias Revix.Repo

  def add_place(entry_uri, place_uri)
      when is_binary(entry_uri) and is_binary(place_uri) do
    case get_entry_place(entry_uri, place_uri) do
      nil ->
        %EntryPlace{}
        |> EntryPlace.create_changeset(%{entry_uri: entry_uri, place_uri: place_uri})
        |> Repo.insert()
        |> tap_ok(fn _ -> EntryRevisions.record_uri(entry_uri) end)

      %EntryPlace{} = ep ->
        {:ok, ep}
    end
  end

  def remove_place(entry_uri, place_uri)
      when is_binary(entry_uri) and is_binary(place_uri) do
    case get_entry_place(entry_uri, place_uri) do
      nil ->
        {:error, :not_found}

      %EntryPlace{} = ep ->
        ep |> Repo.delete() |> tap_ok(fn _ -> EntryRevisions.record_uri(entry_uri) end)
    end
  end

  def get_places_for_entry(entry_uri) do
    Repo.all(
      from ep in EntryPlace,
        where: ep.entry_uri == ^entry_uri,
        order_by: [asc: ep.inserted_at],
        preload: [:place]
    )
  end

  def place_of?(place_uri, entry_uri) do
    Repo.exists?(
      from ep in EntryPlace,
        where: ep.entry_uri == ^entry_uri and ep.place_uri == ^place_uri
    )
  end

  defp get_entry_place(entry_uri, place_uri) do
    Repo.one(
      from ep in EntryPlace,
        where: ep.entry_uri == ^entry_uri and ep.place_uri == ^place_uri
    )
  end

  defp tap_ok({:ok, _} = result, fun) do
    fun.(result)
    result
  end

  defp tap_ok(result, _fun), do: result
end
