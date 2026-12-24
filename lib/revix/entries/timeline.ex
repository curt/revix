defmodule Revix.Entries.Timeline do
  @moduledoc """
  A person's timeline: what they and the people they follow published, newest
  published first.
  """

  import Revix.Entries.Query

  alias Revix.Entries.Entry
  alias Revix.People.Scope
  alias Revix.Repo

  @doc """
  Published check-ins, posts and top-level remote notes `scope` may see, by
  them or people they follow. Opts: `:limit` (default 50) and `:before`, the
  `{published_at_utc, id}` of the last entry already read.
  """
  def list(%Scope{person: %{uri: viewer_uri}} = scope, opts \\ []) do
    Entry
    |> top_level()
    |> published_posts()
    |> by_self_or_followed(viewer_uri)
    |> audience(scope)
    |> maybe_before_published(Keyword.get(opts, :before))
    |> order_by_published()
    |> maybe_limit(Keyword.get(opts, :limit, 50))
    |> with_entry_preloads()
    |> Repo.all()
  end
end
