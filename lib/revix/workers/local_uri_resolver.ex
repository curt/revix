defmodule Revix.Workers.LocalUriResolver do
  @moduledoc """
  Resolves any local URL for an entry to its canonical URI, so inbound
  references match stored rows.
  """

  alias Revix.Entries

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

  defp extract_local_entry_id(url) do
    local_host = Revix.URLs.local_host()

    case URI.parse(url) do
      %URI{host: ^local_host, path: "/" <> rest} ->
        rest |> String.split("/") |> entry_id_in_path()

      _ ->
        nil
    end
  end

  defp entry_id_in_path([type, id | _]) when type in @local_entry_route_prefixes,
    do: valid_id_or_nil(id, valid_base58_id?(id))

  defp entry_id_in_path(_segments), do: nil

  defp valid_id_or_nil(id, true), do: id
  defp valid_id_or_nil(_id, false), do: nil

  defp valid_base58_id?(id) do
    String.length(id) == 11 and
      String.graphemes(id) |> Enum.all?(&String.contains?(@base58_alphabet, &1))
  end
end
