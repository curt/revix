defmodule RevixWeb.OAuthAuthorizeHTML do
  @moduledoc """
  Renders the OAuth consent and error pages.
  """
  use RevixWeb, :html

  alias RevixWeb.AppScopes

  embed_templates "o_auth_authorize_html/*"

  defp error_message(:invalid_client),
    do: gettext("The request names an app this site doesn’t know.")

  defp error_message(:invalid_redirect_uri),
    do: gettext("The app asked to return somewhere this site can’t send you back to.")
end
