defmodule RevixWeb.ActivityComponentsTest do
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.PeopleFixtures

  alias RevixWeb.ActivityComponents
  alias RevixWeb.EntryActionComponents
  alias RevixWeb.PersonComponents
  alias RevixWeb.PlaceComponents

  describe "visibility_toggle/1" do
    test "is a labelled group, not a label, so caption clicks pick nothing" do
      form = Phoenix.Component.to_form(%{"visibility" => "followers"}, as: :post)

      html =
        render_component(&EntryActionComponents.visibility_toggle/1,
          field: form[:visibility],
          options: RevixWeb.Live.EntryHelpers.visibility_options()
        )

      refute html =~ "<label"
      assert html =~ ~s(role="group")
      assert html =~ ~s(aria-labelledby="post_visibility-visibility-label")
      assert html =~ ~s(id="post_visibility-visibility-label")
      assert html =~ ~s(data-visibility-option="followers" aria-pressed="true")
    end
  end

  describe "activity_feed/1" do
    test "renders all activity variants as timeline rows" do
      now_local = ~N[2026-05-26 10:00:00]
      now_utc = ~U[2026-05-26 10:00:00Z]
      author = person_fixture()

      activities = [
        {:checkin,
         %{
           author: author,
           url: "https://example.com/checkins/1",
           place: %{name: "Cafe"},
           companions: [],
           starts_at_local: now_local,
           starts_tz: "UTC",
           starts_at_utc: now_utc
         }},
        {:post,
         %{
           author: author,
           url: "https://example.com/posts/1",
           name: "Post One",
           published_at_local: now_local,
           published_tz: "UTC",
           published_at_utc: now_utc
         }},
        {:draft,
         %{
           type: :post,
           author: author,
           id: "draftOne001",
           url: "https://example.com/posts/2",
           name: "Draft One",
           updated_at: ~U[2026-05-26 11:00:00Z]
         }},
        {:like,
         %{
           author: author,
           object: %{
             type: :checkin,
             place: %{name: "Cafe"},
             url: "https://example.com/checkins/1"
           },
           published_at_local: now_local,
           published_tz: "UTC",
           published_at_utc: now_utc
         }},
        {:comment,
         %{
           id: "c-feed",
           author: author,
           in_reply_to: %{
             type: :checkin,
             url: "https://example.com/checkins/1",
             place: %{name: "Cafe"}
           },
           published_at_local: now_local,
           published_tz: "UTC",
           published_at_utc: now_utc
         }}
      ]

      html = render_component(&ActivityComponents.activity_feed/1, activities: activities)

      assert html =~ "checked into"
      assert html =~ "posted"
      assert html =~ "Draft"
      assert html =~ "liked"
      assert html =~ "replied to"
    end

    test "renders one row per activity in a grid" do
      author = person_fixture()
      now_local = ~N[2026-05-26 10:00:00]
      now_utc = ~U[2026-05-26 10:00:00Z]

      activities = [
        {:post,
         %{
           author: author,
           url: "https://example.com/posts/1",
           name: "First",
           published_at_local: now_local,
           published_tz: "UTC",
           published_at_utc: now_utc
         }},
        {:post,
         %{
           author: author,
           url: "https://example.com/posts/2",
           name: "Second",
           published_at_local: now_local,
           published_tz: "UTC",
           published_at_utc: now_utc
         }}
      ]

      html = render_component(&ActivityComponents.activity_feed/1, activities: activities)

      assert html =~ "grid grid-cols-"
      refute html =~ "timeline"
      assert (html |> String.split("<li") |> length()) - 1 == 2
    end

    test "renders no like_group or comment_group markup" do
      html = render_component(&ActivityComponents.activity_feed/1, activities: [])
      refute html =~ "like_group"
      refute html =~ "comment_group"
    end
  end

  describe "activity_feed/1 paging" do
    defp feed(attrs) do
      author = person_fixture()

      post =
        {:post,
         %{
           author: author,
           url: "https://example.com/posts/1",
           name: "First",
           published_at_local: ~N[2026-05-26 10:00:00],
           published_tz: "UTC",
           published_at_utc: ~U[2026-05-26 10:00:00Z]
         }}

      render_component(
        &ActivityComponents.activity_feed/1,
        Map.merge(%{activities: [post]}, attrs)
      )
      |> LazyHTML.from_fragment()
    end

    defp has?(doc, selector), do: LazyHTML.query(doc, selector) |> Enum.count() > 0

    test "a feed with more pages offers a Load more button and a status region" do
      doc = feed(%{has_more: true})

      assert has?(doc, ~s(#activity-feed-sentinel button#load-more[type="button"]))
      assert has?(doc, ~s(#activity-feed-sentinel #activity-feed-status[role="status"]))
      assert has?(doc, ~s(#activity-feed-status[phx-update="ignore"]))
      refute has?(doc, "#activity-feed-end")
    end

    test "a paged feed that has run out says so" do
      doc = feed(%{has_more: false})

      refute has?(doc, "#load-more")

      assert doc |> LazyHTML.query("#activity-feed-end") |> LazyHTML.text() =~
               "That's everything."

      # Focus lands here when the focused Load more button goes away.
      assert doc |> LazyHTML.query("#activity-feed-end") |> LazyHTML.attribute("tabindex") == [
               "-1"
             ]
    end

    test "an empty paged feed doesn't claim to have reached the end" do
      refute feed(%{has_more: false, activities: []}) |> has?("#activity-feed-end")
    end

    test "an unpaged feed shows neither the button nor the end" do
      doc = feed(%{})

      refute has?(doc, "#load-more")
      refute has?(doc, "#activity-feed-end")
    end
  end

  describe "remote notes and likes of remote entries" do
    test "a top-level remote note links to its page here" do
      note = %{
        id: "abcdefghijk",
        type: :note,
        origin: :remote,
        author: nil,
        url: "https://remote.example.com/notes/1",
        content_html: "<p>Remote words</p><p>and &lt;more&gt;</p>",
        content: nil,
        in_reply_to_uri: nil,
        published_at_local: ~N[2026-05-26 10:00:00],
        published_tz: "UTC",
        published_at_utc: ~U[2026-05-26 10:00:00Z]
      }

      html = render_component(&ActivityComponents.activity_feed/1, activities: [{:note, note}])

      assert html =~ "posted"
      assert html =~ ~s(href="/notes/abcdefghijk")
      refute html =~ ~s(href="https://remote.example.com/notes/1")
      assert html =~ "Remote words and &lt;more&gt;"
      refute html =~ "<more>"
    end

    test "a like of a remote note links to its page here and calls it a note" do
      author = person_fixture()

      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{
              id: "abcdefghijk",
              type: :note,
              origin: :remote,
              author: author,
              in_reply_to_uri: nil,
              url: "https://remote.example.com/notes/1"
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ ~s(href="/notes/abcdefghijk")
      assert html =~ "a remote note"
      assert html =~ ~s(href="#{author.url}")
      assert html =~ "hero-globe-alt"
    end

    test "a like of a remote checkin links to its page here" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{
              id: "abcdefghijk",
              type: :checkin,
              origin: :remote,
              url: "https://remote.example.com/checkins/1",
              place: %{name: "Remote Diner"}
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ ~s(href="/notes/abcdefghijk")
      refute html =~ "remote.example.com"
    end
  end

  describe "like activity targets" do
    test "renders liked comment path for note likes" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{type: :note, url: "https://example.com/notes/1"},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "liked"
      assert html =~ "a reply"
    end

    test "falls back to a checkin label when object has no place" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{type: :checkin, url: "https://example.com/checkins/1", place: nil},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "a check-in"
    end

    test "never shows a snippet, even when the liked object has content" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{
              type: :checkin,
              url: "https://example.com/checkins/1",
              place: nil,
              content: "This should never appear"
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      refute html =~ "This should never appear"
      refute html =~ ~s(class="block text-sm text-base-content/70)
    end
  end

  describe "checkin/post/draft rendering details" do
    test "checkin companions show overflow badge" do
      companions = for _ <- 1..6, do: %{person: person_fixture()}

      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: person_fixture(),
            place: %{name: "Cafe"},
            url: "https://example.com/checkins/1",
            companions: companions,
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "with"
      assert html =~ "+1"
    end

    test "companions render before the content snippet" do
      companion = person_fixture()

      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: person_fixture(),
            place: %{name: "Cafe"},
            url: "https://example.com/checkins/1",
            companions: [%{person: companion}],
            content: "Great coffee.",
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      with_index = :binary.match(html, "with") |> elem(0)
      snippet_index = :binary.match(html, "Great coffee.") |> elem(0)
      assert with_index < snippet_index
    end

    test "checkin without place falls back to somewhere/name" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: nil,
            place: nil,
            name: nil,
            companions: [],
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "somewhere"
    end

    test "checkin with content shows a snippet" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: nil,
            url: "https://example.com/checkins/1",
            place: %{name: "Cafe"},
            name: nil,
            companions: [],
            content: "Great coffee and even better pastries.",
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "Great coffee and even better pastries."
    end

    test "checkin without content shows no snippet" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: nil,
            url: "https://example.com/checkins/1",
            place: %{name: "Cafe"},
            name: nil,
            companions: [],
            content: nil,
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      refute html =~ ~s(class="block text-sm text-base-content/70)
    end

    test "post with content shows a snippet" do
      html =
        render_component(&ActivityComponents.post_activity/1,
          post: %{
            author: nil,
            url: "https://example.com/posts/1",
            name: "My Trip",
            content: "We drove up the coast and stopped for lunch."
          }
        )

      assert html =~ "We drove up the coast and stopped for lunch."
    end

    test "snippet renders the same typography as content_html (dashes and smart quotes)" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: nil,
            url: "https://example.com/checkins/1",
            place: %{name: "Cafe"},
            name: nil,
            companions: [],
            content: ~s(Getting --- "toasty!"),
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "Getting — “toasty!”"
      refute html =~ "---"
      refute html =~ ~s("toasty)
    end

    test "snippet does not double-escape HTML entities" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: %{
            author: nil,
            url: "https://example.com/checkins/1",
            place: %{name: "Cafe"},
            name: nil,
            companions: [],
            content: "Salt & pepper",
            starts_at_local: ~N[2026-05-26 10:00:00],
            starts_tz: "UTC",
            starts_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "Salt &amp; pepper"
      refute html =~ "&amp;amp;"
    end

    test "snippet never renders raw markup" do
      html =
        render_component(&ActivityComponents.post_activity/1,
          post: %{
            author: nil,
            url: "https://example.com/posts/1",
            name: "My Trip",
            content: ~s|\\` <img src=x onerror=alert(1)> <a href="https://evil.example">click</a>|
          }
        )

      refute html =~ "<img src=x"
      refute html =~ ~s(<a href="https://evil.example")
      refute html =~ "onerror"
    end

    test "snippet shows entity-encoded markup as text" do
      html =
        render_component(&ActivityComponents.post_activity/1,
          post: %{
            author: nil,
            url: "https://example.com/posts/1",
            name: "My Trip",
            content:
              ~s|Hi &lt;a href="https://evil.example"&gt;click&lt;/a&gt; &lt;img src="https://t.example/p.gif"&gt;|
          }
        )

      refute html =~ ~s(<a href="https://evil.example")
      refute html =~ "<img"
      assert html =~ "&lt;a href="
    end

    test "long content is truncated with an ellipsis" do
      long_content = Enum.map_join(1..50, " ", fn i -> "word#{i}" end)

      html =
        render_component(&ActivityComponents.post_activity/1,
          post: %{
            author: nil,
            url: "https://example.com/posts/1",
            name: "My Trip",
            content: long_content
          }
        )

      assert html =~ "…"
      refute html =~ "word50"
    end

    test "draft activity content links to the post" do
      html =
        render_component(&ActivityComponents.draft_activity/1,
          post: %{
            author: nil,
            url: "https://example.com/posts/2",
            name: "Draft Post"
          }
        )

      assert html =~ "drafted"
      assert html =~ "Draft Post"
    end

    test "draft badge and updated date render in the meta row" do
      author = person_fixture()

      activities = [
        {:draft,
         %{
           type: :post,
           id: "draftPost01",
           author: author,
           url: "https://example.com/posts/2",
           name: "Draft Post",
           updated_at: ~U[2026-05-26 11:00:00Z]
         }}
      ]

      html = render_component(&ActivityComponents.activity_feed/1, activities: activities)

      assert html =~ "Draft"
      assert updated_time(html) == {"2026-05-26", "local"}
      refute html =~ "h-entry"
      refute html =~ "p-author"
    end
  end

  describe "draft_updated/1" do
    test "shows a draft with a zone in that zone, rendered by the server" do
      html =
        render_component(&ActivityComponents.draft_updated/1,
          entry: %{
            id: "draftChk001",
            updated_at: ~U[2026-05-27 03:00:00Z],
            starts_tz: "America/Denver"
          }
        )

      assert updated_time(html) == {"2026-05-26", "server"}
    end

    test "leaves a draft without a zone to the browser, with a UTC fallback" do
      html =
        render_component(&ActivityComponents.draft_updated/1,
          entry: %{id: "draftPst001", updated_at: ~U[2026-05-27 03:00:00Z], starts_tz: nil}
        )

      time = html |> LazyHTML.from_fragment() |> LazyHTML.query("time")

      assert updated_time(html) == {"2026-05-27", "local"}
      assert LazyHTML.attribute(time, "datetime") == ["2026-05-27T03:00:00Z"]
      assert LazyHTML.attribute(time, "phx-hook") == ["LocalDate"]
      assert LazyHTML.attribute(time, "id") == ["draft-updated-draftPst001"]
      assert html =~ ~r/Updated\s*<time/
    end
  end

  # The draft's Updated date text and whether the browser localizes it.
  defp updated_time(html) do
    time = html |> LazyHTML.from_fragment() |> LazyHTML.query("time")
    localized = if LazyHTML.attribute(time, "data-local-date") == [], do: "server", else: "local"
    {time |> LazyHTML.text() |> String.trim(), localized}
  end

  describe "place_result_name/1" do
    test "shows the preferred name first with the local name in parentheses" do
      html =
        render_component(&PlaceComponents.place_result_name/1,
          place: %{name: "Staroměstské náměstí", preferred_name: "Old Town Square"}
        )

      assert html =~
               ~r|<span class="font-medium">Old Town Square</span>\s*<span class="text-base-content/60">\(Staroměstské náměstí\)</span>|
    end

    test "shows only the name when there is no preferred name" do
      html =
        render_component(&PlaceComponents.place_result_name/1,
          place: %{name: "Corner Cafe", preferred_name: nil}
        )

      assert html =~ ~s(<span class="font-medium">Corner Cafe</span>)
      refute html =~ "("
    end
  end

  describe "avatar_image/1" do
    test "renders a 64x64 img with the person's avatar" do
      person = person_fixture()
      html = render_component(&PersonComponents.avatar_image/1, person: person)

      assert html =~ ~s(width="64")
      assert html =~ ~s(height="64")
    end

    test "defaults alt to display name" do
      {:ok, person} =
        person_fixture() |> Revix.People.update_person_display_name(%{display_name: "Erin"})

      html = render_component(&PersonComponents.avatar_image/1, person: person)
      assert html =~ ~s(alt="Erin")
    end

    test "defaults alt to username when display name is blank" do
      person =
        person_fixture()
        |> Ecto.Changeset.change(username: "frank")
        |> Revix.Repo.update!()

      html = render_component(&PersonComponents.avatar_image/1, person: person)
      assert html =~ ~s(alt="frank")
    end

    test "defaults alt to empty string when display name and username are both blank" do
      person = person_fixture()
      html = render_component(&PersonComponents.avatar_image/1, person: person)
      assert html =~ ~s(alt="")
    end

    test "explicit alt attr overrides the default" do
      person = person_fixture()
      html = render_component(&PersonComponents.avatar_image/1, person: person, alt: "Custom")

      assert html =~ ~s(alt="Custom")
    end
  end

  describe "avatar helpers" do
    test "activity_avatar renders nothing for nil author" do
      html = render_component(&PersonComponents.activity_avatar/1, author: nil)
      assert html == ""
    end

    test "activity_avatar sets alt to the author's display name" do
      {:ok, author} =
        person_fixture() |> Revix.People.update_person_display_name(%{display_name: "Erin"})

      html = render_component(&PersonComponents.activity_avatar/1, author: author)
      assert html =~ ~s(alt="Erin")
    end

    test "activity_avatar falls back to username for alt when display name is blank" do
      author =
        person_fixture()
        |> Ecto.Changeset.change(username: "frank")
        |> Revix.Repo.update!()

      html = render_component(&PersonComponents.activity_avatar/1, author: author)
      assert html =~ ~s(alt="frank")
    end
  end

  describe "avatar_stack/1" do
    defp stack(authors, opts \\ []) do
      render_component(
        &PersonComponents.avatar_stack/1,
        Keyword.merge([id: "stack", authors: authors], opts)
      )
      |> LazyHTML.from_fragment()
    end

    defp people(count) do
      for n <- 1..count, do: %{person_fixture() | display_name: "Person #{n}"}
    end

    defp avatar_labels(doc),
      do: doc |> LazyHTML.query("#stack a") |> Enum.map(&LazyHTML.attribute(&1, "aria-label"))

    test "renders every author, in order, up to the max with no overflow chip" do
      doc = stack(people(5))

      assert avatar_labels(doc) == Enum.map(1..5, &["Person #{&1}"])
      assert LazyHTML.query(doc, "#stack [data-overflow]") |> Enum.count() == 0
    end

    test "past the max, shows the first authors and a +N chip for the rest" do
      doc = stack(people(7), max: 5)

      assert avatar_labels(doc) == Enum.map(1..5, &["Person #{&1}"])
      chip = LazyHTML.query(doc, "#stack [data-overflow]")
      assert LazyHTML.text(chip) =~ "+2"
      assert LazyHTML.attribute(chip, "aria-label") == ["and 2 more"]
    end

    test "honors a custom max" do
      doc = stack(people(3), max: 2)

      assert length(avatar_labels(doc)) == 2
      assert LazyHTML.query(doc, "#stack [data-overflow]") |> LazyHTML.text() =~ "+1"
    end

    test "skips missing authors without counting them" do
      [a, b] = people(2)
      doc = stack([nil, a, nil, b], max: 2)

      assert avatar_labels(doc) == [["Person 1"], ["Person 2"]]
      assert LazyHTML.query(doc, "#stack [data-overflow]") |> Enum.count() == 0
    end

    test "unlinked, renders decorative images with no links" do
      doc = stack(people(2), linked: false)

      assert LazyHTML.query(doc, "#stack a") |> Enum.count() == 0
      assert LazyHTML.query(doc, "#stack img") |> LazyHTML.attribute("alt") == ["", ""]
    end

    test "renders nothing for no authors" do
      assert LazyHTML.query(stack([]), "#stack") |> Enum.count() == 0
    end
  end

  describe "comment activity targets" do
    test "shows the remote parent and links to the local reply" do
      author = person_fixture()

      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "local-reply",
            in_reply_to: %{
              id: "remote-parent",
              origin: :remote,
              type: :note,
              in_reply_to_uri: "https://remote.example/notes/parent",
              author: author
            }
          }
        )

      assert html =~ "a remote reply"
      assert html =~ ~s(href="/notes/remote-parent")
      assert html =~ ~s(href="/notes/local-reply")
      assert html =~ ~s(href="#{author.url}")
      assert html =~ "hero-globe-alt"
    end

    test "renders checkin place link for comment on checkin" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c1",
            author: nil,
            in_reply_to: %{
              type: :checkin,
              url: "https://example.com/checkins/1",
              place: %{name: "Cafe Place"}
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "Cafe Place"
      assert html =~ ~s(href="/notes/c1")
    end

    test "shows a snippet of the comment's own content" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c-snip",
            author: nil,
            content: "Totally agree with this take.",
            in_reply_to: %{
              type: :checkin,
              url: "https://example.com/checkins/1",
              place: %{name: "Cafe Place"}
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "Totally agree with this take."
    end

    test "renders post title link for comment on post" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c2",
            author: nil,
            in_reply_to: %{type: :post, url: "https://example.com/posts/1", name: "Post Title"},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "Post Title"
      assert html =~ ~s(href="/notes/c2")
    end

    test "falls back to 'a post' label when post has no name" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c3",
            author: nil,
            in_reply_to: %{type: :post, url: "https://example.com/posts/2", name: nil},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "a post"
      assert html =~ ~s(href="/notes/c3")
    end

    test "falls back to generic label when in_reply_to shape is unknown" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c4",
            author: nil,
            in_reply_to: %{type: :other_thing, url: "https://example.com/x"},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "an entry"
    end

    test "uses checkin fallback label when comment root checkin has no place" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c7",
            author: nil,
            in_reply_to: %{type: :checkin, url: "https://example.com/checkins/3", place: nil},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "a check-in"
      assert html =~ ~s(href="/notes/c7")
    end

    test "does not build comment anchor when comment id is not a binary" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: nil,
            author: nil,
            in_reply_to: %{type: :post, url: "https://example.com/posts/7", name: "Post Seven"},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "Post Seven"
      refute html =~ ~s(href="/notes/)
    end

    test "shows replied to for replies to notes" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c5",
            author: nil,
            in_reply_to: %{type: :note, author: nil},
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ ~s(href="/notes/c5")
      assert html =~ "a reply"
    end

    test "has no link for a reply to a note when its id isn't known" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{id: nil, author: nil, in_reply_to: %{type: :note, author: nil}}
        )

      assert html =~ "replied to"
      refute html =~ ~s(href="/notes/)
    end

    test "walks nested note parents and links to root checkin" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c6",
            author: nil,
            in_reply_to: %{
              type: :note,
              in_reply_to: %{
                type: :note,
                in_reply_to: %{
                  type: :checkin,
                  url: "https://example.com/checkins/root",
                  place: %{name: "Root Place"}
                }
              }
            },
            published_at_local: ~N[2026-05-26 10:00:00],
            published_tz: "UTC",
            published_at_utc: ~U[2026-05-26 10:00:00Z]
          }
        )

      assert html =~ "replied to"
      assert html =~ "Root Place"
      assert html =~ ~s(href="/notes/c6")
    end
  end

  describe "reply to a reply in the feed" do
    defp reply_to_reply(id, parent_author, root) do
      render_component(&ActivityComponents.comment_activity/1,
        comment: %{
          id: id,
          author: nil,
          in_reply_to: %{type: :note, author: parent_author, in_reply_to: root}
        }
      )
    end

    test "shows the avatar of who the reply answers, then the entry" do
      parent = %{person_fixture() | display_name: "Parent Pat"}

      html =
        reply_to_reply("c9", parent, %{
          type: :checkin,
          url: "https://example.com/checkins/9",
          place: %{name: "Nine Place"}
        })

      assert html =~ ~s(href="/notes/c9")
      assert squish(html) =~ "replied to about Nine Place"

      assert html =~
               ~r/replied to\s*<a href="#{Regex.escape(parent.url)}"[^>]*aria-label="Parent Pat".*about/s

      refute html =~ "(to "
    end

    test "labels the avatar with the username, and leaves out a missing author" do
      root = %{type: :post, url: "https://example.com/posts/10", name: "Ten"}
      parent = %{person_fixture() | display_name: nil, username: "pat"}

      assert reply_to_reply("c10", parent, root) =~ ~s(aria-label="pat")

      html = reply_to_reply("c10", nil, root)
      assert squish(html) =~ "replied to Ten"
      refute html =~ "about"
    end

    test "does not name anyone for a reply straight to the entry" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c11",
            author: nil,
            in_reply_to: %{
              type: :post,
              url: "https://example.com/posts/11",
              name: "Eleven",
              author: %{display_name: "Poster Pam", username: "pam"}
            }
          }
        )

      assert squish(html) =~ "replied to Eleven"
      refute html =~ "about"
    end
  end

  defp squish(html) do
    html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.split() |> Enum.join(" ")
  end

  describe "microformats" do
    defp feed_entry(activity) do
      render_component(&ActivityComponents.activity_feed/1, activities: [activity])
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".h-feed .h-entry")
    end

    defp mf2_attr(html, selector, name),
      do: html |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

    defp feed_checkin(attrs) do
      Map.merge(
        %{
          author: nil,
          url: "https://example.com/checkins/1",
          place: %{name: "Cafe"},
          companions: [],
          starts_at_local: ~N[2026-05-01 09:00:00],
          starts_tz: "UTC",
          starts_at_utc: ~U[2026-05-01 09:00:00Z],
          published_at_utc: ~U[2026-05-10 12:00:00Z]
        },
        attrs
      )
    end

    test "a feed checkin is published when published and starts when it starts" do
      entry = feed_entry({:checkin, feed_checkin(%{})})

      assert mf2_attr(entry, ".dt-published", "value") == ["2026-05-10T12:00:00Z"]
      assert mf2_attr(entry, ".dt-start", "datetime") == ["2026-05-01T09:00:00Z"]
    end

    test "a feed checkin without a place name still has its publish time" do
      entry = feed_entry({:checkin, feed_checkin(%{place: nil, name: nil})})

      assert mf2_attr(entry, ".dt-published", "value") == ["2026-05-10T12:00:00Z"]
    end

    test "a feed post's time is its publish time" do
      entry =
        feed_entry(
          {:post,
           %{
             author: nil,
             url: "https://example.com/posts/1",
             name: "A walk",
             published_at_local: ~N[2026-05-10 12:00:00],
             published_tz: "UTC",
             published_at_utc: ~U[2026-05-10 12:00:00Z]
           }}
        )

      assert mf2_attr(entry, ".dt-published", "datetime") == ["2026-05-10T12:00:00Z"]
      assert mf2_attr(entry, ".dt-start", "datetime") == []
    end

    test "a like of a post is a like of that post, by its name" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{type: :post, name: "A walk", url: "https://example.com/posts/1"}
          }
        )
        |> LazyHTML.from_fragment()

      assert mf2_attr(html, "a.u-like-of", "href") == ["https://example.com/posts/1"]
      assert html |> LazyHTML.query("a.u-like-of") |> LazyHTML.text() |> String.trim() == "A walk"
    end

    for name <- [nil, ""] do
      test "a like of a post named #{inspect(name)} is a like of a post" do
        html =
          render_component(&ActivityComponents.like_activity/1,
            like: %{
              author: nil,
              object: %{type: :post, name: unquote(name), url: "https://example.com/p"}
            }
          )
          |> LazyHTML.from_fragment()

        assert html |> LazyHTML.query("a.u-like-of") |> LazyHTML.text() |> String.trim() ==
                 "a post"
      end
    end

    test "a like of a checkin links it by its place's name" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{type: :checkin, place: %{name: "Cafe"}, url: "https://example.com/c/1"}
          }
        )
        |> LazyHTML.from_fragment()

      assert html |> LazyHTML.query("a.u-like-of") |> LazyHTML.text() |> String.trim() == "Cafe"
    end

    test "a like of a checkin without a place links it as a checkin" do
      html =
        render_component(&ActivityComponents.like_activity/1,
          like: %{
            author: nil,
            object: %{type: :checkin, place: nil, url: "https://example.com/checkins/1"}
          }
        )
        |> LazyHTML.from_fragment()

      assert mf2_attr(html, "a.u-like-of", "href") == ["https://example.com/checkins/1"]

      assert html |> LazyHTML.query("a.u-like-of") |> LazyHTML.text() |> String.trim() ==
               "a check-in"
    end

    test "a like of a missing object likes nothing" do
      html =
        render_component(&ActivityComponents.like_activity/1, like: %{author: nil, object: nil})

      assert html =~ "a check-in"
      refute html =~ "u-like-of"
    end

    test "a reply to a comment has its own url" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{
            id: "c7",
            url: "https://example.com/notes/c7",
            author: nil,
            in_reply_to: %{type: :note, author: nil, url: "https://example.com/notes/c1"}
          }
        )
        |> LazyHTML.from_fragment()

      assert mf2_attr(html, ".u-url", "value") == ["https://example.com/notes/c7"]
      assert mf2_attr(html, ".u-in-reply-to", "value") == ["https://example.com/notes/c1"]
    end

    test "a reply to a comment without a url has no url property" do
      html =
        render_component(&ActivityComponents.comment_activity/1,
          comment: %{id: "c8", author: nil, in_reply_to: %{type: :note, author: nil}}
        )

      refute html =~ "u-url"
    end
  end

  describe "clickable rows" do
    @ts %{
      published_at_local: ~N[2026-05-26 10:00:00],
      published_tz: "UTC",
      published_at_utc: ~U[2026-05-26 10:00:00Z]
    }

    defp primary_hrefs(component, assigns) do
      component
      |> render_component(assigns)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a.activity-link")
      |> LazyHTML.attribute("href")
    end

    defp checkin(attrs) do
      Map.merge(
        %{
          author: nil,
          place: %{name: "Cafe"},
          url: "https://example.com/checkins/1",
          companions: []
        },
        attrs
      )
    end

    test "the author avatar cell shades on hover like the row body" do
      author = person_fixture()

      activity =
        {:post, Map.merge(@ts, %{author: author, name: nil, url: "https://example.com/posts/1"})}

      [avatar] =
        render_component(&ActivityComponents.activity_feed/1, activities: [activity])
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("li > a")
        |> LazyHTML.attribute("class")

      classes = String.split(avatar)
      assert "hover:bg-base-200" in classes
      assert "rounded-box" in classes
      refute "rounded-full" in classes
    end

    test "avatars outside the feed's author column stay round and unshaded" do
      [class] =
        render_component(&PersonComponents.activity_avatar/1, author: person_fixture())
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("a")
        |> LazyHTML.attribute("class")

      assert "rounded-full" in String.split(class)
      refute "hover:bg-base-200" in String.split(class)
    end

    test "the row body hovers, stretches its primary link, and raises other links" do
      activity =
        {:post, Map.merge(@ts, %{author: nil, name: nil, url: "https://example.com/posts/1"})}

      [body] =
        render_component(&ActivityComponents.activity_feed/1, activities: [activity])
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("li > div")
        |> LazyHTML.attribute("class")

      for class <- [
            "relative",
            "has-[.activity-link]:hover:bg-base-200",
            "[&_a:not(.activity-link)]:relative",
            "[&_a:not(.activity-link)]:z-10",
            "has-[.activity-link:focus-visible]:ring-2",
            "has-[.activity-link:focus-visible]:ring-accent"
          ] do
        assert class in String.split(body), "missing #{class}"
      end
    end

    test "the primary link covers the row" do
      html =
        render_component(&ActivityComponents.post_activity/1,
          post: %{author: nil, url: "https://example.com/posts/1", name: "Trip"}
        )

      [class] =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("a.activity-link")
        |> LazyHTML.attribute("class")

      assert "after:absolute" in String.split(class)
      assert "after:inset-0" in String.split(class)
    end

    test "a checkin's place link is primary; tags and companions are not" do
      companion = person_fixture()

      assert primary_hrefs(&ActivityComponents.checkin_activity/1,
               checkin:
                 checkin(%{
                   companions: [%{person: companion}],
                   tags: [%{id: "abc", slug: "hiking", name: "Hiking"}]
                 })
             ) == ["https://example.com/checkins/1"]
    end

    test "a checkin without a place links its name to the checkin" do
      html =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: checkin(%{place: nil, name: "Home"})
        )

      doc = LazyHTML.from_fragment(html)

      assert doc |> LazyHTML.query("a.activity-link.u-url.p-name") |> LazyHTML.attribute("href") ==
               ["https://example.com/checkins/1"]

      assert doc |> LazyHTML.query("a.activity-link") |> LazyHTML.text() |> String.trim() ==
               "Home"

      assert doc |> LazyHTML.query("data.u-url") |> Enum.count() == 0
    end

    test "a placed checkin's primary link is its u-url and p-name" do
      html = render_component(&ActivityComponents.checkin_activity/1, checkin: checkin(%{}))

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("a.activity-link.u-url.p-name")
             |> LazyHTML.attribute("href") == ["https://example.com/checkins/1"]
    end

    test "an unplaced checkin without a url shows its name unlinked" do
      doc =
        render_component(&ActivityComponents.checkin_activity/1,
          checkin: checkin(%{place: nil, name: "Home", url: nil})
        )
        |> LazyHTML.from_fragment()

      assert doc |> LazyHTML.query("span.p-name") |> LazyHTML.text() == "Home"
      assert doc |> LazyHTML.query("a.activity-link") |> Enum.count() == 0
    end

    test "a like's primary link is its u-like-of" do
      like_of = fn object ->
        render_component(&ActivityComponents.like_activity/1,
          like: %{author: nil, object: object}
        )
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("a.activity-link.u-like-of")
        |> LazyHTML.attribute("href")
      end

      assert like_of.(%{type: :note, url: "https://example.com/notes/1"}) ==
               ["https://example.com/notes/1"]

      assert like_of.(%{
               id: "abcdefghijk",
               type: :note,
               origin: :remote,
               author: person_fixture(),
               in_reply_to_uri: nil
             }) == ["/notes/abcdefghijk"]
    end

    test "a checkin with neither place nor url has no primary link" do
      assert primary_hrefs(&ActivityComponents.checkin_activity/1,
               checkin: checkin(%{place: nil, name: nil, url: nil})
             ) == []
    end

    test "posts, drafts, and remote notes link their names" do
      assert primary_hrefs(&ActivityComponents.post_activity/1,
               post: %{author: nil, name: nil, url: "https://example.com/posts/1"}
             ) == ["https://example.com/posts/1"]

      assert primary_hrefs(&ActivityComponents.draft_activity/1,
               post: %{name: nil, url: "https://example.com/posts/2"}
             ) == ["https://example.com/posts/2"]

      assert primary_hrefs(&ActivityComponents.draft_checkin_activity/1,
               checkin: %{id: "draftChk001", place: nil, name: nil}
             ) == ["/checkins/draftChk001/edit"]

      assert primary_hrefs(&ActivityComponents.remote_note_activity/1,
               note: %{id: "abcdefghijk", url: "https://remote.example/n/1"}
             ) == ["/notes/abcdefghijk"]
    end

    test "a like links the liked entry" do
      like = fn object -> %{author: nil, object: object} end

      assert primary_hrefs(&ActivityComponents.like_activity/1,
               like: like.(%{type: :post, url: "https://example.com/posts/1", name: "P"})
             ) == ["https://example.com/posts/1"]

      assert primary_hrefs(&ActivityComponents.like_activity/1,
               like: like.(%{type: :note, url: "https://example.com/notes/1"})
             ) == ["https://example.com/notes/1"]

      assert primary_hrefs(&ActivityComponents.like_activity/1,
               like:
                 like.(%{
                   id: "abcdefghijk",
                   type: :note,
                   origin: :remote,
                   author: person_fixture(),
                   in_reply_to_uri: nil
                 })
             ) == ["/notes/abcdefghijk"]

      assert primary_hrefs(&ActivityComponents.like_activity/1, like: like.(nil)) == []
    end

    test "a reply links its own page" do
      comment = fn attrs -> render_comment_hrefs(attrs) end

      assert comment.(%{
               id: "c1",
               in_reply_to: %{type: :post, url: "https://example.com/posts/1", name: "P"}
             }) == ["/notes/c1"]

      assert comment.(%{id: "c2", in_reply_to: %{type: :note, author: nil}}) == ["/notes/c2"]

      assert comment.(%{
               id: "c3",
               in_reply_to: %{
                 id: "remote-parent",
                 origin: :remote,
                 type: :note,
                 in_reply_to_uri: "https://remote.example/notes/parent",
                 author: person_fixture()
               }
             }) == ["/notes/c3"]

      assert comment.(%{
               id: nil,
               in_reply_to: %{type: :post, url: "https://example.com/posts/1", name: "P"}
             }) == []
    end

    defp render_comment_hrefs(attrs),
      do:
        primary_hrefs(&ActivityComponents.comment_activity/1,
          comment: Map.put(attrs, :author, nil)
        )
  end
end
