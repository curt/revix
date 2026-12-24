defmodule Revix.Entries.Reader do
  @moduledoc """
  Reads any single entry, local or remote, and the conversation below it, for
  a viewer who may see it.

  A note is as visible as the check-in, post or top-level note its
  conversation hangs off, and outlives that one's deletion, as on its page.
  An entry that is deleted, or that the viewer may not see, is
  `{:error, :not_found}`, so its existence isn't revealed.
  """

  import Ecto.Query
  import Revix.Entries.Query

  alias Revix.Entries
  alias Revix.Entries.Conversation
  alias Revix.Entries.Conversations
  alias Revix.Entries.Entry
  alias Revix.Repo

  @doc "The check-in, post or note `id`, loaded for display."
  def get_entry(id, scope) do
    with {:ok, entry, _root} <- get_with_root(id, scope), do: {:ok, entry}
  end

  @doc """
  `{:ok, entry, root}`: as `get_entry/2`, with the entry its conversation
  hangs off, which for a check-in or post is itself.
  """
  def get_with_root(id, scope) do
    with {:ok, entry} <- fetch(id),
         {:ok, root, _ancestors} <- Conversations.ancestor_chain(entry),
         :ok <- Entries.authorize_view(root, scope),
         true <- Entries.can_view?(root, scope) do
      {:ok, entry, root}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The conversation below entry `id`, as `Entries.Conversation` orders it. Each
  row also has `:in_reply_to_id`, the id of the listed note, or of the entry
  itself, that it replies to; nil when that isn't here. Deleted notes keep
  their rows.
  """
  def get_replies(id, scope) do
    with {:ok, entry, root} <- get_with_root(id, scope) do
      notes = Conversations.get_conversation(root)
      ids = Map.new([entry | notes], &{&1.uri, &1.id})

      {:ok,
       entry
       |> rows(root, notes)
       |> Enum.map(&Map.put(&1, :in_reply_to_id, ids[&1.note.in_reply_to_uri]))}
    end
  end

  defp rows(%{uri: uri}, %{uri: uri}, notes), do: Conversation.flatten(uri, notes)
  defp rows(%{uri: uri}, _root, notes), do: Conversation.subtree(uri, notes)

  defp fetch(id) do
    Entry
    |> where([e], e.id == ^id and e.type in [:checkin, :post, :note] and is_nil(e.tombstoned_at))
    |> with_entry_preloads()
    |> Repo.one()
    |> entry_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end
end
