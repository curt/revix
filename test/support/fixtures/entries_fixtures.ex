defmodule Revix.EntriesFixtures do
  @moduledoc """
  Test helpers for creating check-ins, posts, drafts, comments, and replies.
  """

  alias Revix.Entries
  alias Revix.Entries.Entry
  alias Revix.Repo

  def checkin_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    {_convo_id, context_uri} = Revix.ActivityPub.TagUri.generate("convo")

    author_uri =
      if Map.has_key?(attrs, :author_uri) do
        attrs.author_uri
      else
        person = Revix.PeopleFixtures.person_fixture()
        person.uri
      end

    {:ok, entry} =
      %Entry{}
      |> Ecto.Changeset.change(
        Map.merge(
          %{
            id: id,
            uri: "https://example.com/checkins/#{id}",
            url: "https://example.com/checkins/#{id}",
            context: context_uri,
            type: :checkin,
            origin: :local,
            author_uri: author_uri,
            place_uri: "https://example.com/places/default",
            starts_at_utc: DateTime.utc_now(:second),
            starts_at_local: NaiveDateTime.utc_now(:second),
            starts_tz: "America/New_York",
            published_at_utc: DateTime.utc_now(:second),
            published_at_local: NaiveDateTime.utc_now(:second),
            published_tz: "America/New_York"
          },
          attrs
        )
      )
      |> Repo.insert()

    entry
  end

  def post_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    {_convo_id, context_uri} = Revix.ActivityPub.TagUri.generate("convo")

    author_uri =
      if Map.has_key?(attrs, :author_uri) do
        attrs.author_uri
      else
        person = Revix.PeopleFixtures.person_fixture()
        person.uri
      end

    {:ok, entry} =
      %Entry{}
      |> Ecto.Changeset.change(
        Map.merge(
          %{
            id: id,
            uri: "https://example.com/posts/#{id}",
            url: "https://example.com/posts/#{id}",
            context: context_uri,
            type: :post,
            origin: :local,
            author_uri: author_uri,
            published_at_utc: DateTime.utc_now(:second),
            published_at_local: NaiveDateTime.utc_now(:second),
            published_tz: "America/New_York"
          },
          attrs
        )
      )
      |> Repo.insert()

    entry
  end

  def draft_post_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    {_convo_id, context_uri} = Revix.ActivityPub.TagUri.generate("convo")

    author_uri =
      if Map.has_key?(attrs, :author_uri) do
        attrs.author_uri
      else
        person = Revix.PeopleFixtures.person_fixture()
        person.uri
      end

    {:ok, entry} =
      %Entry{}
      |> Ecto.Changeset.change(
        Map.merge(
          %{
            id: id,
            uri: "https://example.com/posts/#{id}",
            url: "https://example.com/posts/#{id}",
            context: context_uri,
            type: :post,
            origin: :local,
            author_uri: author_uri
          },
          attrs
        )
      )
      |> Repo.insert()

    entry
  end

  @doc "A note from another server; top-level unless `attrs` give `:in_reply_to_uri`."
  def remote_note_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()
    now = DateTime.utc_now(:second)

    %Entry{
      id: id,
      uri: "https://remote.example/notes/#{id}",
      url: "https://remote.example/notes/#{id}",
      type: :note,
      origin: :remote,
      author_uri: "https://remote.example/users/alice",
      content_html: "<p>Hello from afar</p>",
      published_at_utc: now,
      published_at_local: DateTime.to_naive(now),
      published_tz: "UTC"
    }
    |> Ecto.Changeset.change(attrs)
    |> Repo.insert!()
  end

  def comment_fixture(scope, checkin, attrs \\ %{}) do
    merged = Map.merge(%{"content" => "A test comment.", "published_tz" => "UTC"}, attrs)
    uri_fn = fn id -> "https://example.com/notes/#{id}" end
    {:ok, comment} = Entries.Notes.create_reply(scope, checkin, merged, uri_fn, uri_fn)
    comment
  end

  @doc "The lowest of `depth` replies, each to the one before, under `root`."
  def deep_reply_fixture(scope, root, depth),
    do: Enum.reduce(1..depth, root, fn _, parent -> comment_fixture(scope, parent) end)

  @doc "A top-level note from another server that gave no publish time."
  def undated_remote_note_fixture do
    checkin_fixture(%{
      type: :note,
      origin: :remote,
      author_uri: "https://remote.example.com/users/bob",
      published_at_utc: nil,
      published_at_local: nil,
      published_tz: nil
    })
  end

  @doc "A draft on this site, since deleted: only its URI is left to reply to."
  def deleted_draft_fixture(attrs \\ %{}) do
    uri = Revix.URLs.absolute_url("/posts/#{Revix.Ecto.Base58Id.autogenerate()}")
    {:ok, draft} = attrs |> Map.put(:uri, uri) |> draft_post_fixture() |> Entries.delete_entry()
    draft
  end

  @doc """
  A comment on `parent` whose row is gone, as deleting one left things before
  comments were tombstoned. Reply to it with `draft_comment_fixture/3`.
  """
  def erased_comment_fixture(scope, parent) do
    uri = Revix.URLs.absolute_url("/notes/#{Revix.Ecto.Base58Id.autogenerate()}")

    scope
    |> draft_comment_fixture(parent)
    |> Ecto.Changeset.change(uri: uri)
    |> Repo.update!()
    |> Repo.delete!()
  end

  @doc """
  A comment under a draft, inserted directly: `create_reply/6` refuses them
  now, but ones it once allowed are still stored.
  """
  def draft_comment_fixture(scope, parent, attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()

    %Entry{
      id: id,
      type: :note,
      origin: :local,
      uri: "https://example.com/notes/#{id}",
      url: "https://example.com/notes/#{id}",
      author_uri: scope.person.uri,
      in_reply_to_uri: parent.uri,
      context: parent.context
    }
    |> Entry.comment_changeset(
      Map.merge(%{"content" => "A draft's comment.", "published_tz" => "UTC"}, attrs)
    )
    |> Repo.insert!()
  end

  def reply_fixture(scope, parent_comment, attrs \\ %{}) do
    merged = Map.merge(%{"content" => "A test reply.", "published_tz" => "UTC"}, attrs)
    uri_fn = fn id -> "https://example.com/notes/#{id}" end
    {:ok, reply} = Entries.Notes.create_reply(scope, parent_comment, merged, uri_fn, uri_fn)
    reply
  end
end
