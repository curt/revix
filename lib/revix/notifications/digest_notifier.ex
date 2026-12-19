defmodule Revix.Notifications.DigestNotifier do
  @moduledoc """
  Builds the subscriber digest email (plain text + HTML).

  Given an unsubscribe URL builder, it offers RFC 8058 one-click unsubscribe
  (`List-Unsubscribe` plus `List-Unsubscribe-Post`) and a footer link; without
  one, `List-Unsubscribe` falls back to the notification settings page.
  """

  import Swoosh.Email

  alias Revix.Mailer
  alias Revix.Mailer.Layout
  alias Revix.Notifications.Notification
  alias Revix.People.Person

  # Section order and headings for grouping notifications by type.
  @sections [
    owner_entry: "New posts",
    followed_entry: "From people you follow",
    companion_tag: "Tagged",
    reply: "Replies",
    like: "Likes",
    registration: "New members"
  ]

  @doc """
  Builds a `%Swoosh.Email{}` for `subscriber` covering `notifications`.

  `ctx` is a map with `:settings_url` (string or nil), `:site_title` (string)
  and `:unsubscribe_url_fn` (person id -> one-click URL, or nil).
  """
  def build(%Person{} = subscriber, notifications, ctx) do
    ctx = Map.put(ctx, :unsubscribe_url, unsubscribe_url(ctx[:unsubscribe_url_fn], subscriber))

    new()
    |> to(subscriber.email)
    |> from(Mailer.sender(ctx[:site_title]))
    |> list_unsubscribe(ctx)
    |> subject(subject_line(ctx))
    |> text_body(render_text(notifications, ctx))
    |> html_body(render_html(notifications, ctx))
  end

  defp unsubscribe_url(nil, _subscriber), do: nil
  defp unsubscribe_url(url_fn, subscriber), do: url_fn.(subscriber.id)

  defp list_unsubscribe(email, %{unsubscribe_url: url}) when is_binary(url) do
    email
    |> header("List-Unsubscribe", "<#{url}>")
    |> header("List-Unsubscribe-Post", "List-Unsubscribe=One-Click")
  end

  defp list_unsubscribe(email, %{settings_url: url}) when is_binary(url),
    do: header(email, "List-Unsubscribe", "<#{url}>")

  defp list_unsubscribe(email, _ctx), do: email

  defp subject_line(ctx), do: "#{site_title(ctx)} activity digest"

  defp site_title(ctx), do: ctx[:site_title] || "Revix"

  ## Plain text

  defp render_text(notifications, ctx) do
    sections =
      notifications
      |> group()
      |> Enum.map_join("\n\n", &text_section/1)

    """
    #{subject_line(ctx)}

    #{sections}

    --
    #{text_footer(ctx)}
    """
  end

  defp text_section({heading, entries}) do
    lines = Enum.map_join(entries, "\n", &text_line/1)
    "#{heading}\n#{String.duplicate("-", String.length(heading))}\n#{lines}"
  end

  defp text_line(%Notification{summary: summary, url: nil}), do: "* #{summary}"
  defp text_line(%Notification{summary: summary, url: url}), do: "* #{summary}\n  #{url}"

  defp text_footer(ctx) do
    text_unsubscribe_line(ctx.unsubscribe_url) <>
      text_settings_line(ctx[:settings_url]) <> "\nPlease do not reply to this message."
  end

  defp text_unsubscribe_line(nil), do: ""
  defp text_unsubscribe_line(url), do: "Unsubscribe: #{url}\n"

  defp text_settings_line(nil), do: "Change your notification frequency in your account settings."

  defp text_settings_line(url), do: "Change your notification frequency: #{url}"

  ## HTML

  defp render_html(notifications, ctx) do
    sections =
      notifications
      |> group()
      |> Enum.map_join("\n", &html_section/1)

    Layout.html(subject_line(ctx), """
    <h2>#{html_escape(subject_line(ctx))}</h2>
    #{sections}
    <hr>
    <p>#{html_footer(ctx)}</p>
    """)
  end

  defp html_section({heading, entries}) do
    items = Enum.map_join(entries, "\n", &html_line/1)
    "<h3>#{heading}</h3>\n<ul>\n#{items}\n</ul>"
  end

  defp html_line(%Notification{summary: summary, url: nil}),
    do: "<li>#{html_escape(summary)}</li>"

  defp html_line(%Notification{summary: summary, url: url}) do
    "<li>#{html_escape(summary)} &mdash; <a href=\"#{html_escape(url)}\">#{html_escape(url)}</a></li>"
  end

  defp html_footer(ctx) do
    html_unsubscribe_line(ctx.unsubscribe_url) <>
      html_settings_line(ctx[:settings_url]) <> " Please do not reply to this message."
  end

  defp html_unsubscribe_line(nil), do: ""

  defp html_unsubscribe_line(url),
    do: "<a href=\"#{html_escape(url)}\">Unsubscribe</a>. "

  defp html_settings_line(nil), do: "Change your notification frequency in your account settings."

  defp html_settings_line(url),
    do: "<a href=\"#{html_escape(url)}\">Change your notification frequency</a>."

  defp html_escape(value), do: Layout.escape(value)

  ## Grouping

  defp group(notifications) do
    by_type = Enum.group_by(notifications, & &1.type)

    for {type, heading} <- @sections,
        entries = Map.get(by_type, type, []),
        entries != [] do
      {heading, entries}
    end
  end
end
