defmodule Revix.Entries.EntryImportChangesetTest do
  use ExUnit.Case, async: true

  alias Revix.Entries.Entry

  defp errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end)
  end

  @checkin %{
    "content" => "Coffee *here*",
    "published_at_utc" => "2024-03-10T18:30:00Z",
    "published_tz" => "America/Denver",
    "starts_at_utc" => "2024-03-10T18:15:00.250Z",
    "starts_tz" => "America/Denver"
  }

  describe "import_checkin_changeset/2" do
    test "keeps the original times and derives local times in each zone" do
      changeset = Entry.import_checkin_changeset(%Entry{}, @checkin)

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :published_at_utc) == ~U[2024-03-10 18:30:00Z]
      assert Ecto.Changeset.get_change(changeset, :published_at_local) == ~N[2024-03-10 12:30:00]
      assert Ecto.Changeset.get_change(changeset, :published_tz) == "America/Denver"
      assert Ecto.Changeset.get_change(changeset, :starts_at_utc) == ~U[2024-03-10 18:15:00Z]
      assert Ecto.Changeset.get_change(changeset, :starts_at_local) == ~N[2024-03-10 12:15:00]
      assert Ecto.Changeset.get_change(changeset, :starts_tz) == "America/Denver"
    end

    test "derives each local time from its own zone" do
      attrs = Map.merge(@checkin, %{"published_tz" => "Asia/Tokyo"})

      changeset = Entry.import_checkin_changeset(%Entry{}, attrs)

      assert Ecto.Changeset.get_change(changeset, :published_at_local) == ~N[2024-03-11 03:30:00]
      assert Ecto.Changeset.get_change(changeset, :starts_at_local) == ~N[2024-03-10 12:15:00]
    end

    test "renders the Markdown content" do
      changeset = Entry.import_checkin_changeset(%Entry{}, @checkin)

      assert Ecto.Changeset.get_change(changeset, :content) == "Coffee *here*"
      assert Ecto.Changeset.get_change(changeset, :content_html) =~ "<em>here</em>"
    end

    test "doesn't need content" do
      changeset = Entry.import_checkin_changeset(%Entry{}, Map.delete(@checkin, "content"))

      assert changeset.valid?
    end

    test "requires the times and zones" do
      changeset = Entry.import_checkin_changeset(%Entry{}, %{})

      assert %{
               published_at_utc: ["can't be blank"],
               published_tz: ["can't be blank"],
               starts_at_utc: ["can't be blank"],
               starts_tz: ["can't be blank"]
             } = errors(changeset)
    end

    test "rejects an unknown zone" do
      attrs = Map.merge(@checkin, %{"published_tz" => "Mars/Olympus", "starts_tz" => "Nope"})

      changeset = Entry.import_checkin_changeset(%Entry{}, attrs)

      assert %{published_tz: ["is not a valid timezone"], starts_tz: ["is not a valid timezone"]} =
               errors(changeset)
    end

    test "starts a conversation when there is none and keeps an existing one" do
      fresh = Entry.import_checkin_changeset(%Entry{}, @checkin)
      assert "tag:" <> _ = Ecto.Changeset.get_change(fresh, :context)

      kept = Entry.import_checkin_changeset(%Entry{context: "tag:example,2024:convo-1"}, @checkin)
      assert Ecto.Changeset.get_field(kept, :context) == "tag:example,2024:convo-1"
    end

    test "ignores fields the caller may not set" do
      attrs =
        Map.merge(@checkin, %{
          "uri" => "https://evil.example/x",
          "author_uri" => "https://evil.example/u",
          "origin" => "remote",
          "place_uri" => "https://evil.example/p",
          "name" => "Named"
        })

      changes = Entry.import_checkin_changeset(%Entry{}, attrs).changes

      refute Map.has_key?(changes, :uri)
      refute Map.has_key?(changes, :author_uri)
      refute Map.has_key?(changes, :origin)
      refute Map.has_key?(changes, :place_uri)
      refute Map.has_key?(changes, :name)
    end
  end

  @post %{
    "name" => "A walk",
    "content" => "Long **walk**",
    "published_at_utc" => "2023-07-01T02:00:00Z",
    "published_tz" => "America/Los_Angeles"
  }

  describe "import_post_changeset/2" do
    test "keeps the original publish time and derives the local time" do
      changeset = Entry.import_post_changeset(%Entry{}, @post)

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :name) == "A walk"
      assert Ecto.Changeset.get_change(changeset, :published_at_utc) == ~U[2023-07-01 02:00:00Z]
      assert Ecto.Changeset.get_change(changeset, :published_at_local) == ~N[2023-06-30 19:00:00]
      assert Ecto.Changeset.get_change(changeset, :published_tz) == "America/Los_Angeles"
      assert Ecto.Changeset.get_change(changeset, :content_html) =~ "<strong>walk</strong>"
      assert "tag:" <> _ = Ecto.Changeset.get_change(changeset, :context)
    end

    test "doesn't need a name or content" do
      attrs = Map.drop(@post, ["name", "content"])

      assert Entry.import_post_changeset(%Entry{}, attrs).valid?
    end

    test "requires the publish time and zone" do
      assert %{published_at_utc: ["can't be blank"], published_tz: ["can't be blank"]} =
               errors(Entry.import_post_changeset(%Entry{}, %{}))
    end

    test "rejects an unknown zone" do
      changeset = Entry.import_post_changeset(%Entry{}, %{@post | "published_tz" => "Nope"})

      assert %{published_tz: ["is not a valid timezone"]} = errors(changeset)
    end

    test "ignores start times" do
      attrs = Map.merge(@post, %{"starts_at_utc" => "2023-07-01T01:00:00Z", "starts_tz" => "UTC"})

      changes = Entry.import_post_changeset(%Entry{}, attrs).changes

      refute Map.has_key?(changes, :starts_at_utc)
      refute Map.has_key?(changes, :starts_tz)
    end
  end
end
