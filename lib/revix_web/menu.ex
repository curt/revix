defmodule RevixWeb.Menu do
  @moduledoc """
  Owns which pages the site menu lists, in order, and for whom. Leaving a page
  out only hides its link; the page's route still guards it.
  """

  use Gettext, backend: RevixWeb.Gettext
  use RevixWeb, :verified_routes

  alias Revix.People.Scope
  alias RevixWeb.Locale

  @doc """
  The entries `scope` sees, labeled and linked in the current locale. A link
  has a `:label` and `:path`, and maybe a `:new` link for creating one or a
  `:method`. A group has a `:label` and its links as `:entries`.
  """
  def entries(scope) do
    for {access, entry} <- definitions(), allowed?(access, scope), do: resolve_new(entry, scope)
  end

  defp resolve_new(%{new: {access, new}} = entry, scope),
    do: put_new_link(allowed?(access, scope), entry, new)

  defp resolve_new(entry, _scope), do: entry

  defp put_new_link(true, entry, new), do: %{entry | new: new}
  defp put_new_link(false, entry, _new), do: Map.delete(entry, :new)

  defp allowed?(:everyone, _scope), do: true
  defp allowed?(:signed_out, scope), do: is_nil(scope)
  defp allowed?(:signed_in, scope), do: not is_nil(scope)
  defp allowed?(:contributor, scope), do: Scope.contributor?(scope)
  defp allowed?(:owner, scope), do: Scope.owner?(scope)

  # Built per call: labels and paths depend on the request's locale.
  defp definitions do
    [
      {:everyone,
       gettext("Posts")
       |> link(~p"/posts")
       |> with_new(:owner, link(gettext("New post"), ~p"/posts/new"))},
      {:everyone,
       gettext("Check-ins")
       |> link(~p"/checkins")
       |> with_new(:signed_in, link(gettext("New check-in"), ~p"/checkins/new"))},
      {:everyone,
       gettext("Places")
       |> link(~p"/places")
       |> with_new(:owner, link(gettext("New place"), ~p"/places/new"))},
      {:everyone,
       gettext("Traces")
       |> link(~p"/traces")
       |> with_new(:contributor, link(gettext("Upload trace"), ~p"/traces/new"))},
      {:signed_in, link(gettext("Following"), ~p"/following")},
      {:signed_in, %{label: gettext("Settings"), entries: settings()}},
      {:owner, %{label: gettext("Admin"), entries: admin()}},
      {:everyone, link(gettext("Credits"), ~p"/credits")},
      {:signed_in, Map.put(link(gettext("Sign out"), ~p"/people/signout"), :method, "delete")},
      {:signed_out, link(gettext("Sign in"), ~p"/people/signin")}
    ]
  end

  defp settings do
    [
      link(gettext("Profile"), ~p"/people/settings"),
      link(gettext("Notifications"), ~p"/settings/notifications"),
      link(gettext("Apps"), ~p"/settings/apps")
    ]
  end

  defp admin do
    [
      link(gettext("Pings"), ~p"/pings"),
      link(gettext("Fetch"), ~p"/fetch"),
      link(gettext("Site"), ~p"/settings/site"),
      link(gettext("People"), ~p"/settings/people"),
      link(gettext("Blocks"), ~p"/settings/blocks"),
      link(gettext("Tokens"), ~p"/settings/tokens")
    ]
  end

  defp link(label, path), do: %{label: label, path: Locale.localize_path(path)}

  defp with_new(entry, access, new), do: Map.put(entry, :new, {access, new})
end
