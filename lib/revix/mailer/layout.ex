defmodule Revix.Mailer.Layout do
  @moduledoc """
  Wraps email HTML bodies in a complete document, so mail filters see a
  well-formed message rather than a bare fragment.
  """

  @doc """
  A full HTML document titled `title` (escaped) around `inner` (trusted HTML).
  """
  def html(title, inner) do
    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{escape(title)}</title>
    </head>
    <body style="font-family: sans-serif; line-height: 1.5;">
    #{String.trim_trailing(inner)}
    </body>
    </html>
    """
  end

  @doc "`value` as a string with HTML metacharacters escaped."
  def escape(value) do
    value
    |> to_string()
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end
end
