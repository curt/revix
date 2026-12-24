defmodule Revix.Federation.ActivityIds do
  @moduledoc """
  Tracks the ids a remote person has used for one follow or like, so that
  activities arriving late or out of order don't change a newer one.

  Records keep the current id in a field of their own (`uri` or `like_uri`),
  plus `earlier_uris`, `uri_replaced_at` and `undone_uris`.

  Ids carry no order. Undoing the current one may be a real undo, or an older
  activity and its Undo arriving after the newer one. If it replaced another id
  within a day, it counts as the latter.
  """

  import Ecto.Changeset, only: [change: 2]

  @max_ids 20
  @replaced_recently 24 * 60 * 60

  @doc "Whether `id` was undone, which makes an activity carrying it stale."
  def undone?(record, id), do: id in record.undone_uris

  @doc "Makes `id` the current one in `field`."
  def replace(record, field, id), do: replace(record, field, id, Map.fetch!(record, field))

  defp replace(record, _field, id, id), do: change(record, %{})

  defp replace(record, field, id, current) do
    change(record, %{
      field => id,
      earlier_uris: record.earlier_uris |> List.delete(id) |> add(current),
      uri_replaced_at: DateTime.utc_now(:second)
    })
  end

  @doc """
  Undoes `id`. Returns `:ended` if that undoes the record itself, or
  `{:kept, changeset}` if only the id is to be remembered as undone.
  """
  def undo(record, field, id), do: undo(record, field, id, Map.fetch!(record, field))

  defp undo(%{earlier_uris: []}, _field, id, id), do: :ended

  defp undo(record, field, id, id),
    do: undo_current(record, field, id, replaced_recently?(record))

  defp undo(record, _field, id, _current) do
    {:kept,
     change(record, %{
       earlier_uris: List.delete(record.earlier_uris, id),
       undone_uris: add(record.undone_uris, id)
     })}
  end

  defp undo_current(%{earlier_uris: [previous | rest]} = record, field, id, true) do
    {:kept,
     change(record, %{
       field => previous,
       earlier_uris: rest,
       undone_uris: add(record.undone_uris, id)
     })}
  end

  defp undo_current(_record, _field, _id, _replaced_recently?), do: :ended

  @doc "Drops the earlier ids, for a record starting over."
  def reset(record), do: change(record, %{earlier_uris: [], uri_replaced_at: nil})

  defp replaced_recently?(%{uri_replaced_at: at}),
    do: DateTime.diff(DateTime.utc_now(), at) < @replaced_recently

  defp add(ids, id), do: Enum.take([id | List.delete(ids, id)], @max_ids)
end
