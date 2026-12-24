defmodule Revix.AppIdempotency do
  @moduledoc """
  Lets an app retry a request that creates an entry without creating it twice.

  An app that never saw the answer sends the request again with the same
  idempotency key. For a day, the same key from the same sign-in finds the
  entry it first created, whatever else the request says.
  """

  import Ecto.Query

  alias Revix.AppIdempotency.Key
  alias Revix.Repo

  @key_lifetime_s 86_400

  @doc """
  Runs `save` unless `once`, a `{grant_id, key}` or nil, already created an
  entry. `save` gets a function to call with the new entry inside its
  transaction, which it must roll back, returning the error, if that fails.

  Returns what `save` does, `{:repeat, entry}`, or an error when the key
  created an entry of another type than `type`. Opts: `:now`.
  """
  def run(once, type, opts, save) do
    now = now(opts)

    with nil <- first(once, type, now) do
      fn entry -> remember(once, entry, now) end
      |> save.()
      |> settled(once, type, now)
    end
  end

  @doc "Deletes keys too old to count. Returns `{:ok, count}`."
  def purge_expired(opts \\ []) do
    {count, _} = Key |> expired(now(opts)) |> Repo.delete_all()
    {:ok, count}
  end

  # A request racing this one won.
  defp settled({:error, :already_saved}, once, type, now), do: first(once, type, now)
  defp settled(result, _once, _type, _now), do: result

  # The racing request waits here on the unique index until this one commits,
  # then drops its own entry.
  defp remember(nil, entry, _now), do: {:ok, entry}

  defp remember({grant_id, key} = once, entry, now) do
    once |> keys() |> expired(now) |> Repo.delete_all()

    %Key{grant_id: grant_id, key: key, entry_id: entry.id, inserted_at: now}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:grant_id, :key])
    |> Repo.insert()
    |> remembered(entry)
  end

  defp remembered({:ok, _key}, entry), do: {:ok, entry}
  defp remembered({:error, _taken}, _entry), do: {:error, :already_saved}

  defp first(nil, _type, _now), do: nil

  defp first(once, type, now) do
    once
    |> keys()
    |> where([k], k.inserted_at > ^cutoff(now))
    |> join(:inner, [k], e in assoc(k, :entry))
    |> select([_k, e], e)
    |> Repo.one()
    |> repeated(type)
  end

  defp repeated(nil, _type), do: nil
  defp repeated(%{type: type} = entry, type), do: {:repeat, entry}

  defp repeated(_entry, _type) do
    {:error, {:invalid_field, :idempotency_key, "was already used for another kind of entry"}}
  end

  defp keys({grant_id, key}), do: where(Key, [k], k.grant_id == ^grant_id and k.key == ^key)
  defp expired(query, now), do: where(query, [k], k.inserted_at <= ^cutoff(now))
  defp cutoff(now), do: DateTime.add(now, -@key_lifetime_s)
  defp now(opts), do: Keyword.get_lazy(opts, :now, fn -> DateTime.utc_now(:second) end)
end
