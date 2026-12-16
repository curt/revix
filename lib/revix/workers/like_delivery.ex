defmodule Revix.Workers.LikeDelivery do
  @moduledoc """
  Routes a local person's Like or Undo{Like} activity.

  A like of a local entry goes to every follower of the entry's author (of the
  root's author, for a reply under a followers-only root), unless its
  conversation is instance-only or private; a like
  of a remote entry goes to the remote author's inbox, whether or not a copy
  of the entry is stored here. Nothing goes to a blocked author or to an
  object on a blocked host, and a remote author whose inbox can't be found
  fails the job.
  """

  alias Revix.{Blocks, Entries, Federation, Follows, People}
  alias Revix.Entries.Entry

  def deliver(like, activity) do
    with {:ok, actor} <- People.get_local_person_by_uri(like.author_uri) do
      like.object_uri
      |> Entries.get_entry_by_uri()
      |> deliver_for_object(like, activity, actor)
    end
  end

  defp deliver_for_object({:ok, %Entry{origin: :local} = entry}, _like, activity, actor) do
    entry
    |> Entries.Conversations.addressed_as_conversation()
    |> deliver_to_followers(activity, actor)
  end

  defp deliver_for_object({:ok, %Entry{origin: :remote} = entry}, _like, activity, actor),
    do: deliver_to_author(entry.author_uri, activity, actor)

  defp deliver_for_object({:error, :not_found}, like, activity, actor) do
    with {:ok, author_uri} <- object_author(like.object_uri, Blocks.blocked?(like.object_uri)) do
      deliver_to_author(author_uri, activity, actor)
    end
  end

  # A blocked author, or an object on a blocked host, gets nothing; that's a
  # deliberate skip, not a failure.
  defp deliver_to_author(author_uri, activity, actor),
    do: deliver_unless_blocked(Blocks.blocked?(author_uri), author_uri, activity, actor)

  defp deliver_unless_blocked(true, _author_uri, _activity, _actor), do: :ok

  defp deliver_unless_blocked(false, author_uri, activity, actor) do
    with {:ok, inbox_url} <- Federation.resolve_inbox(author_uri) do
      Federation.deliver(activity, inbox_url, actor)
    end
  end

  # Instance and private conversations stay here; their likes go nowhere.
  defp deliver_to_followers(%Entry{visibility: visibility}, _activity, _actor)
       when visibility in [:instance, :private],
       do: :ok

  defp deliver_to_followers(entry, activity, actor) do
    entry
    |> audience_owner_uri()
    |> Follows.get_deliverable_followers()
    |> Enum.each(&deliver_to_follower(&1, activity, actor))
  end

  defp audience_owner_uri(%Entry{audience_author: %{uri: uri}}), do: uri
  defp audience_owner_uri(%Entry{author_uri: uri}), do: uri

  defp deliver_to_follower(follow, activity, actor) do
    follow.follower_uri
    |> Federation.resolve_inbox()
    |> deliver_to_inbox(activity, actor)
  end

  defp deliver_to_inbox({:ok, inbox_url}, activity, actor),
    do: Federation.deliver(activity, inbox_url, actor)

  defp deliver_to_inbox(_unresolved, _activity, _actor), do: :ok

  defp object_author(_object_uri, true = _blocked), do: :ok

  defp object_author(object_uri, false) do
    with {:ok, object} <- Federation.fetch_actor(object_uri),
         attributed_to when is_binary(attributed_to) <- object["attributedTo"] do
      {:ok, attributed_to}
    else
      _ -> {:error, :no_attributed_to}
    end
  end
end
