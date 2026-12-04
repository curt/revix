defmodule Revix.Tags.TagTest do
  use Revix.DataCase, async: true

  alias Revix.Tags.Tag

  @base %{author_uri: "https://example.com/people/a", name: "Camino de Santiago"}

  describe "create_changeset/2" do
    test "builds the slug from the name" do
      changeset = Tag.create_changeset(%Tag{}, @base)
      assert changeset.valid?
      assert get_change(changeset, :slug) == "camino-de-santiago"
    end

    test "requires a name and an author" do
      changeset = Tag.create_changeset(%Tag{}, %{})
      assert %{name: ["can't be blank"], author_uri: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects a name that makes an empty slug" do
      changeset = Tag.create_changeset(%Tag{}, %{@base | name: "!!!"})
      assert %{slug: ["can't be blank"]} = errors_on(changeset)
    end

    test "renders content to HTML" do
      changeset = Tag.create_changeset(%Tag{}, Map.put(@base, :content, "A *long* walk"))
      assert get_change(changeset, :content_html) =~ "<em>long</em>"
    end

    test "reports content that can't be rendered" do
      changeset = Tag.create_changeset(%Tag{}, Map.put(@base, :content, "```\nunclosed fence"))
      assert %{content: ["could not be converted to HTML"]} = errors_on(changeset)
    end

    test "ignores fields it does not permit" do
      attrs = Map.merge(@base, %{slug: "chosen", origin: :remote, content_html: "<b>x</b>"})
      changeset = Tag.create_changeset(%Tag{}, attrs)
      assert get_change(changeset, :slug) == "camino-de-santiago"
      assert get_change(changeset, :origin) == nil
      assert get_change(changeset, :content_html) == nil
    end
  end

  describe "update_changeset/2" do
    test "changes the name and content but never the slug" do
      tag = %Tag{name: "Old", slug: "old", content: "x"}
      changeset = Tag.update_changeset(tag, %{name: "New name", content: "*y*", slug: "nope"})
      assert get_change(changeset, :name) == "New name"
      assert get_change(changeset, :content_html) =~ "<em>y</em>"
      assert get_change(changeset, :slug) == nil
    end

    test "clearing the content clears its HTML" do
      tag = %Tag{name: "Old", slug: "old", content: "x", content_html: "<p>x</p>"}
      changeset = Tag.update_changeset(tag, %{content: nil})
      assert changeset.changes == %{content: nil, content_html: nil}
    end

    test "requires a name" do
      changeset = Tag.update_changeset(%Tag{name: "Old", slug: "old"}, %{name: ""})
      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "slug_changeset/2" do
    test "changes only the slug" do
      tag = %Tag{name: "Old", slug: "old"}
      changeset = Tag.slug_changeset(tag, %{slug: "new-slug", name: "nope"})
      assert changeset.changes == %{slug: "new-slug"}
    end

    test "rejects a malformed slug" do
      changeset = Tag.slug_changeset(%Tag{slug: "old"}, %{slug: "Not OK"})

      assert %{slug: ["use only lowercase letters, digits, and hyphens"]} =
               errors_on(changeset)
    end

    test "rejects a blank slug" do
      changeset = Tag.slug_changeset(%Tag{slug: "old"}, %{slug: ""})
      assert %{slug: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "slugify/1" do
    test "is empty for anything but text" do
      assert Tag.slugify(nil) == ""
      assert Tag.slugify("Camino de Santiago") == "camino-de-santiago"
    end
  end

  describe "remote_changeset/2" do
    test "marks the tag remote and keeps the given slug and uri" do
      changeset =
        Tag.remote_changeset(%Tag{}, %{
          author_uri: "https://remote.example/users/b",
          name: "Hiking",
          slug: "hiking",
          uri: "https://remote.example/tags/hiking"
        })

      assert changeset.valid?
      assert get_change(changeset, :origin) == :remote
      assert get_change(changeset, :uri) == "https://remote.example/tags/hiking"
    end
  end
end
