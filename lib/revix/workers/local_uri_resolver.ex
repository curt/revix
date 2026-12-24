defmodule Revix.Workers.LocalUriResolver do
  @moduledoc """
  Resolves any local URL for an entry or person, in any locale, to its
  canonical URI, so inbound references match stored rows.
  """

  alias Revix.Entries
  alias Revix.People

  # Update this list when a new entry type is added
  @local_entry_route_prefixes ~w[checkins notes posts]

  @doc """
  Maps a note's `inReplyTo` and `context` from any local URL form to the
  entry's canonical URI.
  """
  def normalize_note(note) do
    note
    |> Map.update("inReplyTo", nil, &resolve/1)
    |> Map.update("context", nil, &resolve/1)
  end

  @doc """
  The canonical URI of the local person at `url`: their URI, or a page of
  theirs in any locale. `{:error, :not_found}` for anyone else.
  """
  def resolve_local_person(url) when is_binary(url) do
    with {:error, :not_found} <- People.get_local_person_by_uri(url) do
      url |> local_segments() |> person_at()
    end
    |> person_uri()
  end

  defp person_uri({:ok, person}), do: {:ok, person.uri}
  defp person_uri(error), do: error

  defp person_at(["people", id]), do: People.get_local_person(id)
  defp person_at(["@" <> username]), do: People.get_local_person_by_username(username)
  defp person_at([_locale, "people", id]), do: person_at(["people", id])
  defp person_at([_locale, "@" <> _ = handle]), do: person_at([handle])
  defp person_at(_segments), do: {:error, :not_found}

  def resolve(nil), do: nil

  def resolve(value) when is_binary(value) do
    do_resolve(Entries.get_entry_by_uri(value), value)
  end

  defp do_resolve({:ok, %{uri: uri}}, _value), do: uri

  @base58_alphabet "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

  defp do_resolve({:error, :not_found}, value) do
    case extract_local_entry_id(value) do
      nil -> value
      id -> resolve_by_id(Entries.get_entry(id), value)
    end
  end

  defp resolve_by_id({:ok, %{uri: uri}}, _fallback), do: uri
  defp resolve_by_id({:error, :not_found}, fallback), do: fallback

  defp extract_local_entry_id(url), do: url |> local_segments() |> entry_id_in_path()

  defp local_segments(url) do
    local_host = Revix.URLs.local_host()

    case URI.parse(url) do
      %URI{host: ^local_host, path: "/" <> rest} -> String.split(rest, "/")
      _ -> []
    end
  end

  defp entry_id_in_path([type, id | _]) when type in @local_entry_route_prefixes,
    do: valid_id_or_nil(id, valid_base58_id?(id))

  defp entry_id_in_path([_locale, type, id | _]), do: entry_id_in_path([type, id])

  defp entry_id_in_path(_segments), do: nil

  defp valid_id_or_nil(id, true), do: id
  defp valid_id_or_nil(_id, false), do: nil

  defp valid_base58_id?(id) do
    String.length(id) == 11 and
      String.graphemes(id) |> Enum.all?(&String.contains?(@base58_alphabet, &1))
  end
end
