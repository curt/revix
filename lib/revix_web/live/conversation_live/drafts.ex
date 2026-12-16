defmodule RevixWeb.ConversationLive.Drafts do
  @moduledoc """
  What was being written in the conversation's dialog, kept per target (the
  entry replied to, or the note edited) until saved. Blank drafts aren't kept.
  """

  @doc "The draft for `composer`'s target, or a fresh one holding `default_content`."
  def get(drafts, composer, default_content) do
    Map.get(drafts, key(composer), %{
      content: default_content,
      removed_image_ids: MapSet.new(),
      photos_dropped?: false
    })
  end

  def put(drafts, composer, draft), do: put(drafts, key(composer), draft, blank?(draft))

  def delete(drafts, composer), do: Map.delete(drafts, key(composer))

  defp put(drafts, key, _draft, true), do: Map.delete(drafts, key)
  defp put(drafts, key, draft, false), do: Map.put(drafts, key, draft)

  defp blank?(%{content: content, removed_image_ids: removed, photos_dropped?: dropped}),
    do: String.trim(content) == "" and MapSet.size(removed) == 0 and not dropped

  defp key(%{mode: :reply, parent: %{uri: uri}}), do: {:reply, uri}
  defp key(%{mode: :edit, note: %{id: id}}), do: {:edit, id}
end
