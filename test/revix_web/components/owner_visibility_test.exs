defmodule RevixWeb.OwnerVisibilityTest do
  use ExUnit.Case, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Revix.People.Person
  alias Revix.People.Scope

  # Components render inside a request, where RevixWeb.Plugs.PutLocale has run.
  setup do
    RevixWeb.Locale.put("en")
  end

  defp scope(role, uri \\ "https://example.com/people/me"),
    do: Scope.for_person(%Person{role: role, uri: uri, email: "me@example.com"})

  describe "navigation" do
    defp nav_hrefs(scope) do
      assigns = %{scope: scope, site: %Revix.Sites.Site{title: "Revix"}}

      ~H"""
      <RevixWeb.Layouts.app flash={%{}} current_scope={@scope} site={@site}>
        page
      </RevixWeb.Layouts.app>
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
    end

    @owner_links ~w(/posts/new /places/new /pings /fetch /settings/site /settings/people /settings/blocks /settings/tokens)

    test "shows the owner-only links to the owner" do
      hrefs = nav_hrefs(scope(:owner))
      for link <- @owner_links, do: assert(link in hrefs, link)
    end

    test "hides the owner-only links from everyone else" do
      for role <- [:contributor, :user] do
        hrefs = nav_hrefs(scope(role))
        for link <- @owner_links, do: refute(link in hrefs, "#{role} sees #{link}")
      end
    end
  end

  describe "entry_owner_actions/1" do
    defp actions(scope, author_uri) do
      assigns = %{scope: scope, author: author_uri}

      ~H"""
      <RevixWeb.EntryActionComponents.entry_owner_actions
        current_scope={@scope}
        entry_author_uri={@author}
        has_images={true}
        edit_href="/edit"
        retransform_href="/retransform"
        entry_label="checkin"
      />
      """
      |> rendered_to_string()
    end

    test "offers Re-transform photos to the owner on someone else's entry" do
      html = actions(scope(:owner), "https://example.com/people/someone-else")
      assert html =~ ~s(href="/retransform")
      refute html =~ ~s(href="/edit")
    end

    test "offers only Edit to an author who isn't the owner" do
      html = actions(scope(:contributor), "https://example.com/people/me")
      assert html =~ ~s(href="/edit")
      refute html =~ ~s(href="/retransform")
    end

    test "offers nothing to anyone else" do
      assert actions(scope(:user), "https://example.com/people/someone-else") =~ ~r/\A\s*\z/
    end

    test "offers nothing to a signed-out visitor" do
      assert actions(nil, "https://example.com/people/me") =~ ~r/\A\s*\z/
    end
  end

  describe "visibility_badge/1" do
    @me "https://example.com/people/me"

    defp badge(scope, visibility, opts \\ []) do
      assigns = %{
        scope: scope,
        visibility: visibility,
        author_uri: Keyword.get(opts, :author_uri, @me),
        icon_only: Keyword.get(opts, :icon_only, false)
      }

      ~H"""
      <RevixWeb.EntryActionComponents.visibility_badge
        visibility={@visibility}
        author_uri={@author_uri}
        current_scope={@scope}
        icon_only={@icon_only}
      />
      """
      |> rendered_to_string()
    end

    test "renders every visibility for the author's own entry" do
      for {visibility, icon, label} <- [
            {:public, "hero-globe-alt", "Public"},
            {:instance, "hero-server", "Instance"},
            {:followers, "hero-user-group", "Followers"},
            {:private, "hero-lock-closed", "Private"}
          ] do
        html = badge(scope(:user), visibility)
        # non-public visibilities show the full badge; public only shows with icon_only
        if visibility == :public do
          assert html =~ ~r/\A\s*\z/
        else
          assert html =~ icon
          assert html =~ label
          assert html =~ ~s(title="#{label}")
        end
      end
    end

    test "icon_only shows the icon for any own visibility, label only in the tooltip" do
      html = badge(scope(:user), :instance, icon_only: true)
      assert html =~ "hero-server"
      assert html =~ ~s(title="Instance")
      refute html =~ ~s(>Instance</span>)

      assert badge(scope(:user), :public, icon_only: true) =~ "hero-globe-alt"
    end

    test "renders nothing for someone else's entry, even non-public" do
      html = badge(scope(:user), :private, author_uri: "https://example.com/people/other")
      assert html =~ ~r/\A\s*\z/
    end

    test "renders nothing when signed out" do
      assert badge(nil, :private) =~ ~r/\A\s*\z/
    end
  end

  describe "entry_owner_actions?/3" do
    import RevixWeb.EntryActionComponents, only: [entry_owner_actions?: 3]

    @me "https://example.com/people/me"
    @other "https://example.com/people/someone-else"

    test "is true for the entry's author, with or without images" do
      assert entry_owner_actions?(scope(:user), @me, false)
      assert entry_owner_actions?(scope(:user), @me, true)
    end

    test "is true for the owner on someone else's entry only when it has images" do
      assert entry_owner_actions?(scope(:owner), @other, true)
      refute entry_owner_actions?(scope(:owner), @other, false)
    end

    test "is false for anyone else and for a signed-out visitor" do
      refute entry_owner_actions?(scope(:contributor), @other, true)
      refute entry_owner_actions?(nil, @me, true)
    end
  end

  describe "own_draft?/2" do
    import RevixWeb.EntryActionComponents, only: [own_draft?: 2]

    @me "https://example.com/people/me"
    @other "https://example.com/people/someone-else"
    @draft %{published_at_utc: nil, author_uri: @me}

    test "is true for the draft's author" do
      assert own_draft?(scope(:user), @draft)
    end

    test "is false once published" do
      refute own_draft?(scope(:user), %{@draft | published_at_utc: DateTime.utc_now()})
    end

    test "is false for anyone else, owner included, and when signed out" do
      refute own_draft?(scope(:owner), %{@draft | author_uri: @other})
      refute own_draft?(nil, @draft)
    end
  end
end
