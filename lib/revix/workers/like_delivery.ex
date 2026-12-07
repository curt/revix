defmodule Revix.Workers.LikeDelivery do
  @moduledoc """
  Routes a local person's Like or Undo{Like} activity.

  A like of a local entry goes to every follower of the entry's author; a like
  of a remote entry goes to the remote author's inbox, whether or not a copy
  of the entry is stored here.
  """

  alias Revix.{Entries, Federation, Follows, People}
  alias Revix.Entries.Entry

  def deliver(like, activity) do
    with {:ok, actor} <- People.get_local_person_by_uri(like.author_uri) do
      like.object_uri
      |> Entries.get_entry_by_uri()
      |> deliver_for_object(like, activity, actor)
    end
  end

  defp deliver_for_object({:ok, %Entry{origin: :local} = entry}, _like, activity, actor) do
    entry.author_uri
    |> Follows.get_deliverable_followers()
    |> Enum.each(&deliver_to_follower(&1, activity, actor))
  end

  defp deliver_for_object({:ok, %Entry{origin: :remote} = entry}, _like, activity, actor) do
    entry.author_uri
    |> Federation.resolve_inbox()
    |> deliver_to_inbox(activity, actor)
  end

  defp deliver_for_object({:error, :not_found}, like, activity, actor) do
    with {:ok, inbox_url} <- resolve_object_inbox(like.object_uri) do
      Federation.deliver(activity, inbox_url, actor)
    end
  end

  defp deliver_to_follower(follow, activity, actor) do
    follow.follower_uri
    |> Federation.resolve_inbox()
    |> deliver_to_inbox(activity, actor)
  end

  defp deliver_to_inbox({:ok, inbox_url}, activity, actor),
    do: Federation.deliver(activity, inbox_url, actor)

  defp deliver_to_inbox(_unresolved, _activity, _actor), do: :ok

  defp resolve_object_inbox(object_uri) do
    with {:ok, object} <- Federation.fetch_actor(object_uri),
         attributed_to when is_binary(attributed_to) <- object["attributedTo"] do
      Federation.resolve_inbox(attributed_to)
    else
      _ -> {:error, :no_attributed_to}
    end
  end
end
