defmodule Revix.Mailer.Unsubscribe do
  @moduledoc """
  The unsubscribe headers and footer line that every optional email carries.
  """

  import Swoosh.Email, only: [header: 3]

  alias Revix.Mailer.Layout

  @doc """
  Offers RFC 8058 one-click unsubscribe at `url`. Without one,
  `List-Unsubscribe` falls back to `settings_url`; without either, there is no
  header.
  """
  def put_headers(email, url, _settings_url) when is_binary(url) do
    email
    |> header("List-Unsubscribe", "<#{url}>")
    |> header("List-Unsubscribe-Post", "List-Unsubscribe=One-Click")
  end

  def put_headers(email, nil, settings_url) when is_binary(settings_url),
    do: header(email, "List-Unsubscribe", "<#{settings_url}>")

  def put_headers(email, nil, nil), do: email

  def text_line(nil), do: ""
  def text_line(url), do: "Unsubscribe: #{url}\n"

  def html_line(nil), do: ""
  def html_line(url), do: "<a href=\"#{Layout.escape(url)}\">Unsubscribe</a>. "
end
