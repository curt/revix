defmodule RevixWeb.OAuthAuthorizeHTML do
  @moduledoc """
  Renders the OAuth consent and error pages.
  """
  use RevixWeb, :html

  embed_templates "o_auth_authorize_html/*"

  defp scope_description("read"),
    do: gettext("See your check-ins, posts and other entries, including private ones")

  defp scope_description("write"), do: gettext("Create and edit check-ins and posts as you")

  defp error_message(:invalid_client),
    do: gettext("The request names an app this site doesn’t know.")

  defp error_message(:invalid_redirect_uri),
    do: gettext("The app asked to return somewhere this site can’t send you back to.")
end
