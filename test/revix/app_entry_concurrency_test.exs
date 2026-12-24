defmodule Revix.AppEntryConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Revix.RaceHelpers

  alias Revix.AppEntries
  alias Revix.Ecto.Base58Id
  alias Revix.Entries.Entry
  alias Revix.People.{Person, Scope}
  alias Revix.Repo

  @urls %{post_url: &__MODULE__.post_url/1, tag_uri: &__MODULE__.tag_uri/1}
  @now ~U[2026-12-24 10:00:00Z]

  def post_url(post), do: "https://revix.example/posts/#{post.id}"
  def tag_uri(id), do: "https://revix.example/tags/#{id}"

  setup context do
    id = Base58Id.autogenerate()
    author = %Person{id: id, uri: "https://revix.example/people/#{id}", role: :owner}

    draft =
      unboxed(fn ->
        Repo.insert!(
          struct!(
            %Entry{
              id: id,
              uri: "https://revix.example/entries/#{id}",
              url: "https://revix.example/entries/#{id}",
              author_uri: author.uri,
              origin: :local,
              context: "tag:#{id}",
              content: "Before"
            },
            context.entry
          )
        )
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from e in Entry, where: e.id == ^id)
        Repo.delete_all(from j in Oban.Job, where: j.args["entry_id"] == ^id)
      end)
    end)

    %{
      draft: draft,
      scope: Scope.for_person(author),
      supervisor: start_supervised!(Task.Supervisor)
    }
  end

  defp published do
    now = DateTime.utc_now(:second)
    [published_at_utc: now, published_at_local: DateTime.to_naive(now), published_tz: "Etc/UTC"]
  end

  defp updates(%{id: id}) do
    unboxed(fn ->
      Repo.aggregate(
        from(j in Oban.Job,
          where: j.args["entry_id"] == ^id and j.args["activity_type"] == "Update"
        ),
        :count
      )
    end)
  end

  @tag entry: %{type: :post}
  test "a post published during an edit gets an Update and keeps its visibility",
       %{draft: draft, scope: scope} = context do
    attrs = %{"content" => "After", "visibility" => "private"}

    assert {:ok, _} =
             while_changing(context, draft, published(), fn ->
               AppEntries.update_post(scope, draft.id, attrs, @urls)
             end)

    assert %Entry{content: "After", visibility: :public} = reload(draft)
    assert updates(draft) == 1
  end

  @tag entry: %{
         type: :checkin,
         place_uri: "https://revix.example/places/x",
         starts_at_utc: @now,
         starts_at_local: ~N[2026-12-24 10:00:00],
         starts_tz: "Etc/UTC"
       }
  test "a check-in published during an edit gets an Update and keeps its visibility",
       %{draft: draft, scope: scope} = context do
    attrs = %{"content" => "After", "visibility" => "private"}

    assert {:ok, _} =
             while_changing(context, draft, published(), fn ->
               AppEntries.update_checkin(scope, draft.id, attrs, @urls)
             end)

    assert %Entry{content: "After", visibility: :public} = reload(draft)
    assert updates(draft) == 1
  end
end
