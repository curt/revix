defmodule Revix.People.PersonNotifier do
  @moduledoc """
  Sends account emails: magic-link login (with an optional sign-in code) and
  email-change confirmation.

  Subjects are short and stable (no timestamps), and bodies avoid bulk-mail
  markers such as address greetings and divider lines, which push mail into
  junk folders.
  """

  import Swoosh.Email

  alias Revix.Mailer
  alias Revix.Mailer.Layout
  alias Revix.People.Person
  alias Revix.Sites

  @doc """
  Deliver instructions to update a person email.

  `opts` accepts `:endpoint`, whose site title brands the subject, sender and body.
  """
  def deliver_update_email_instructions(person, url, opts \\ []) do
    deliver(person, url, opts, %{
      subject: "Confirm your new email address",
      lead: &"Confirm your new email address for #{&1}:",
      label: "Confirm your new email address",
      disclaimer: "If you didn't ask to change your email, you can ignore this email."
    })
  end

  @doc """
  Deliver instructions to sign in with a magic link, or to confirm the account
  when the person is unconfirmed.

  `opts` accepts `:code`, a sign-in code offered besides the link, and
  `:endpoint`, whose site title brands the subject, sender and body.
  """
  def deliver_login_instructions(person, url, opts \\ [])

  def deliver_login_instructions(%Person{confirmed_at: nil} = person, url, opts) do
    deliver(person, url, opts, %{
      subject: "Confirm your account",
      intro: &"Welcome to #{&1}.",
      lead: fn _site -> "Confirm your account and sign in:" end,
      label: "Confirm your account",
      disclaimer: "If you didn't create an account, you can ignore this email."
    })
  end

  def deliver_login_instructions(person, url, opts) do
    deliver(person, url, opts, %{
      subject: "Your sign-in link",
      lead: &"Sign in to #{&1}:",
      label: "Sign in",
      disclaimer: "If you didn't ask to sign in, you can ignore this email."
    })
  end

  defp deliver(person, url, opts, copy) do
    title = site_title(opts[:endpoint])
    site = title || sender_name()
    subject = subject_line(title, copy.subject)
    paragraphs = paragraphs(copy, site)

    email =
      new()
      |> to(person.email)
      |> from(Mailer.sender(title))
      |> subject(subject)
      |> text_body(text(paragraphs, url, opts[:code], copy.disclaimer))
      |> html_body(html(subject, paragraphs, url, opts[:code], copy))

    with {:ok, _metadata} <- Mailer.deliver(email) do
      {:ok, email}
    end
  end

  defp paragraphs(%{intro: intro, lead: lead}, site), do: [intro.(site), lead.(site)]
  defp paragraphs(%{lead: lead}, site), do: [lead.(site)]

  # The URL sits alone on its line; extract_person_token/1 in tests relies on it.
  defp text(paragraphs, url, code, disclaimer) do
    Enum.join(paragraphs ++ [url] ++ code_text(code) ++ [disclaimer], "\n\n") <> "\n"
  end

  # The code signs in where the link can't open, such as an app's sign-in sheet.
  defp code_text(nil), do: []
  defp code_text(code), do: ["Or enter this code on the sign-in page: #{code}"]

  defp code_html(nil), do: ""

  defp code_html(code),
    do: "<p>Or enter this code on the sign-in page: <strong>#{Layout.escape(code)}</strong></p>\n"

  defp html(subject, paragraphs, url, code, copy) do
    url = Layout.escape(url)

    body =
      Enum.map_join(paragraphs, "\n", &"<p>#{Layout.escape(&1)}</p>") <>
        """

        <p><a href="#{url}">#{Layout.escape(copy.label)}</a></p>
        <p>Or paste this link into your browser:<br>#{url}</p>
        #{code_html(code)}<p>#{Layout.escape(copy.disclaimer)}</p>
        """

    Layout.html(subject, body)
  end

  defp subject_line(nil, base), do: base
  defp subject_line(title, base), do: "#{title} — #{base}"

  defp sender_name do
    {name, _email} = Mailer.sender()
    name
  end

  defp site_title(nil), do: nil

  defp site_title(endpoint) do
    case Sites.get_site_or_default(endpoint) do
      %{title: title} when is_binary(title) and title != "" -> title
      _ -> nil
    end
  end
end
