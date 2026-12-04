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

  describe "hashtag_name/1 and hashtag_key/1" do
    test "keep letters, digits and underscores, after NFKC" do
      assert Tag.hashtag_name("Coffee Walks") == "CoffeeWalks"
      assert Tag.hashtag_name("Camino-de-Santiago!") == "CaminodeSantiago"
      assert Tag.hashtag_name("coffee_walks") == "coffee_walks"
      assert Tag.hashtag_name("咖啡 散步") == "咖啡散步"
      assert Tag.hashtag_name("ＣＯＦＦＥＥ ２") == "COFFEE2"
    end

    test "the key is the name, lowercased" do
      assert Tag.hashtag_key("Coffee Walks") == "coffeewalks"
      assert Tag.hashtag_key("Café") == "café"
      assert Tag.hashtag_key("ＣＯＦＦＥＥ") == "coffee"
    end

    test "the key is nil when nothing is left" do
      assert Tag.hashtag_key("☕ !!") == nil
      assert Tag.hashtag_key(nil) == nil
    end

    test "the key is always the lowercased hashtag name" do
      for name <- ["Coffee Walks", "ÉTÉ à Paris", "C++", "x_Y-z 9", "ＡＢＣ"] do
        assert Tag.hashtag_key(name) == String.downcase(Tag.hashtag_name(name))
      end
    end
  end

  describe "the hashtag key in changesets" do
    test "create_changeset sets it from the name" do
      changeset = Tag.create_changeset(%Tag{}, @base)
      assert get_change(changeset, :hashtag) == "caminodesantiago"
    end

    test "update_changeset follows a new name and leaves it otherwise" do
      tag = %Tag{name: "Old", slug: "old", hashtag: "old"}
      assert get_change(Tag.update_changeset(tag, %{name: "New Name"}), :hashtag) == "newname"
      refute Map.has_key?(Tag.update_changeset(tag, %{content: "x"}).changes, :hashtag)
    end

    test "names are at most 100 characters" do
      long = String.duplicate("a", 101)
      assert %{name: [_]} = errors_on(Tag.create_changeset(%Tag{}, %{@base | name: long}))
      assert %{name: [_]} = errors_on(Tag.update_changeset(%Tag{name: "x"}, %{name: long}))
      assert Tag.create_changeset(%Tag{}, %{@base | name: String.duplicate("a", 100)}).valid?
    end
  end

  describe "remote_changeset/2" do
    test "marks the tag remote and keeps the given slug and uri" do
      changeset =
        Tag.remote_changeset(%Tag{}, %{
          author_uri: "https://remote.example/users/b",
          name: "Hiking",
          slug: "hiking",
          hashtag: "hiking",
          uri: "https://remote.example/tags/hiking"
        })

      assert changeset.valid?
      assert get_change(changeset, :hashtag) == "hiking"
      assert get_change(changeset, :origin) == :remote
      assert get_change(changeset, :uri) == "https://remote.example/tags/hiking"
    end

    test "requires a hashtag" do
      attrs = %{author_uri: "https://remote.example/users/b", name: "☕", slug: "x"}
      assert %{hashtag: ["can't be blank"]} = errors_on(Tag.remote_changeset(%Tag{}, attrs))
    end
  end
end
