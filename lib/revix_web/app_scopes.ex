defmodule RevixWeb.AppScopes do
  @moduledoc """
  Names the scopes an app may hold, in the reader's language.
  """
  use Gettext, backend: RevixWeb.Gettext

  @doc "What a scope allows, for the consent page."
  def description("read"),
    do: gettext("See your timeline, check-ins, posts and other entries, including private ones")

  def description("write"),
    do: gettext("Create and edit check-ins and posts, like entries and reply as you")

  @doc "A scope's short name. One no longer known shows as it is."
  def label("read"), do: gettext("read")
  def label("write"), do: gettext("write")
  def label(scope), do: scope
end
