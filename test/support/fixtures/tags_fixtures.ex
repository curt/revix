defmodule Revix.TagsFixtures do
  @moduledoc "Inserts tags and their links directly."
  alias Revix.Repo
  alias Revix.Tags.{EntryTag, Tag, TraceTag}

  def tag_fixture(attrs \\ %{}) do
    id = Revix.Ecto.Base58Id.autogenerate()

    author_uri =
      Map.get_lazy(attrs, :author_uri, fn -> Revix.PeopleFixtures.person_fixture().uri end)

    name = Map.get(attrs, :name, "Tag #{id}")

    %Tag{}
    |> Ecto.Changeset.change(
      Map.merge(
        %{
          id: id,
          uri: "https://example.com/tags/#{id}",
          author_uri: author_uri,
          name: name,
          slug: Tag.slugify(name),
          hashtag: Tag.hashtag_key(name),
          origin: :local
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def entry_tag_fixture(entry, tag),
    do: Repo.insert!(%EntryTag{entry_id: entry.id, tag_id: tag.id})

  def trace_tag_fixture(trace, tag),
    do: Repo.insert!(%TraceTag{trace_id: trace.id, tag_id: tag.id})
end
