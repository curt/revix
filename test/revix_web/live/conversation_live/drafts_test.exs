defmodule RevixWeb.ConversationLive.DraftsTest do
  use ExUnit.Case, async: true

  alias RevixWeb.ConversationLive.Drafts

  @reply %{mode: :reply, parent: %{uri: "https://x.test/checkins/1"}}
  @edit %{mode: :edit, note: %{id: "n1"}}

  defp draft(content, opts \\ []) do
    %{
      content: content,
      removed_image_ids: MapSet.new(Keyword.get(opts, :removed, [])),
      photos_dropped?: Keyword.get(opts, :dropped, false)
    }
  end

  test "a target without a draft starts from the default text" do
    assert Drafts.get(%{}, @reply, "@ann ") == draft("@ann ")
  end

  test "keeps a draft per target" do
    drafts = %{} |> Drafts.put(@reply, draft("hi")) |> Drafts.put(@edit, draft("fixed"))

    assert Drafts.get(drafts, @reply, "").content == "hi"
    assert Drafts.get(drafts, @edit, "").content == "fixed"
  end

  test "drops a blank draft" do
    drafts = %{} |> Drafts.put(@reply, draft("hi")) |> Drafts.put(@reply, draft("  "))
    assert drafts == %{}
  end

  test "keeps a draft with only removed photos or dropped uploads" do
    assert %{} |> Drafts.put(@edit, draft("", removed: ["i1"])) |> map_size() == 1
    assert %{} |> Drafts.put(@reply, draft("", dropped: true)) |> map_size() == 1
  end

  test "deletes a target's draft" do
    drafts = %{} |> Drafts.put(@reply, draft("hi")) |> Drafts.delete(@reply)
    assert drafts == %{}
  end
end
