defmodule RevixWeb.PersonRegistrationHTML do
  @moduledoc "The sign-up page, with its ALTCHA widget and honeypot field."

  use RevixWeb, :html

  embed_templates "person_registration_html/*"

  @doc "The ALTCHA widget's text in the current locale, as its `strings` JSON."
  def altcha_strings do
    Jason.encode!(%{
      label: gettext("I'm not a robot"),
      verifying: gettext("Verifying…"),
      verified: gettext("Verified"),
      waitAlert: gettext("Verifying… please wait."),
      verificationRequired: gettext("Verification required."),
      error: gettext("Verification failed. Try again later."),
      expired: gettext("Verification expired. Try again."),
      reload: gettext("Reload"),
      loading: gettext("Loading…")
    })
  end
end
