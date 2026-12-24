defmodule RevixWeb.ApiV1.EntryResponse do
  @moduledoc """
  Answers an app API request with entries, counting their likes and replies
  as the signed-in person sees them.
  """

  import Phoenix.Controller, only: [put_view: 2, render: 3]

  alias Revix.Entries.Engagement
  alias RevixWeb.ApiV1.EntryJSON

  def show(conn, entry) do
    conn
    |> put_view(json: EntryJSON)
    |> render(:show, entry: entry, engagement: engagement(conn, [entry]))
  end

  @doc "`view` is `:index`, or `:timeline` with a `:next_cursor` in `assigns`."
  def list(conn, entries, view \\ :index, assigns \\ []) do
    conn
    |> put_view(json: EntryJSON)
    |> render(view, [entries: entries, engagement: engagement(conn, entries)] ++ assigns)
  end

  defp engagement(conn, entries),
    do: Engagement.for_entries(entries, conn.assigns.current_scope.person.uri)
end
