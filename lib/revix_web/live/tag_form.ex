defmodule RevixWeb.Live.TagForm do
  @moduledoc """
  Tag events shared by the checkin, post and trace form LiveViews:
  `search_tags`, `add_tag`, `create_tag` and `remove_tag`.

  `attach_tags/2` assigns `can_tag`, `tags`, `tag_query` and `tag_results`
  and attaches a `:handle_event` hook. Only owners and contributors may tag,
  and only with their own tags; for anyone else the events do nothing.

  - `:draft` keeps the chosen tags in memory until `save_tags/2` attaches them
    to the new entry. Tags created on the way exist at once.
  - `{:saved, assign_key}` tags and untags the entry or trace in that assign
    at once.
  """
  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4]

  alias Revix.Tags
  alias RevixWeb.CanonicalRoutes

  def attach_tags(socket, mode) do
    can_tag = Tags.can_create?(socket.assigns.current_scope)

    socket
    |> assign(can_tag: can_tag, tag_query: "", tag_results: [])
    |> assign(:tags, initial_tags(socket, mode))
    |> attach_hook(:tag_form, :handle_event, fn event, params, socket ->
      tag_event(event, params, socket, mode, can_tag)
    end)
  end

  @doc "Attaches the tags chosen on a new entry once it is saved."
  def save_tags(socket, entry) do
    Enum.each(socket.assigns.tags, &Tags.tag_entry(socket.assigns.current_scope, entry, &1))
    socket
  end

  defp initial_tags(_socket, :draft), do: []
  defp initial_tags(socket, {:saved, key}), do: saved_tags(Map.fetch!(socket.assigns, key))

  defp saved_tags(%Revix.Traces.Trace{} = trace), do: Tags.list_tags_for_trace(trace)
  defp saved_tags(entry), do: Tags.list_tags_for_entry(entry)

  @tag_events ~w(search_tags add_tag create_tag remove_tag)

  defp tag_event(event, _params, socket, _mode, false) when event in @tag_events,
    do: {:halt, socket}

  defp tag_event("search_tags", %{"tag_query" => query}, socket, _mode, true) do
    chosen = MapSet.new(socket.assigns.tags, & &1.id)

    results =
      socket.assigns.current_scope
      |> Tags.search_own_tags(query)
      |> Enum.reject(&MapSet.member?(chosen, &1.id))

    {:halt, assign(socket, tag_query: query, tag_results: results)}
  end

  defp tag_event("add_tag", %{"id" => id}, socket, mode, true) do
    tag = Enum.find(socket.assigns.tag_results, &(&1.id == id))
    {:halt, socket |> add(tag, mode) |> clear_search()}
  end

  defp tag_event("create_tag", %{"name" => name}, socket, mode, true) do
    socket.assigns.current_scope
    |> Tags.find_or_create_tag(name, &CanonicalRoutes.tag_uri/1)
    |> created(socket, mode)
  end

  defp tag_event("remove_tag", %{"id" => id}, socket, mode, true) do
    tag = Enum.find(socket.assigns.tags, &(&1.id == id))
    {:halt, remove(socket, tag, mode)}
  end

  defp tag_event(_event, _params, socket, _mode, _can_tag), do: {:cont, socket}

  defp created({:ok, tag}, socket, mode), do: {:halt, socket |> add(tag, mode) |> clear_search()}
  defp created({:error, _}, socket, _mode), do: {:halt, socket}

  defp add(socket, nil, _mode), do: socket

  # Creating a tag can find one already chosen; it stays listed once.
  defp add(socket, tag, :draft),
    do: assign(socket, :tags, Enum.uniq_by(socket.assigns.tags ++ [tag], & &1.id))

  defp add(socket, tag, {:saved, key}) do
    item = Map.fetch!(socket.assigns, key)
    tag_item(socket.assigns.current_scope, item, tag)
    assign(socket, :tags, saved_tags(item))
  end

  defp remove(socket, nil, _mode), do: socket

  defp remove(socket, tag, :draft),
    do: assign(socket, :tags, Enum.reject(socket.assigns.tags, &(&1.id == tag.id)))

  defp remove(socket, tag, {:saved, key}) do
    item = Map.fetch!(socket.assigns, key)
    untag_item(socket.assigns.current_scope, item, tag)
    assign(socket, :tags, saved_tags(item))
  end

  defp tag_item(scope, %Revix.Traces.Trace{} = trace, tag), do: Tags.tag_trace(scope, trace, tag)

  defp tag_item(scope, entry, tag),
    do: scope |> Tags.tag_entry(entry, tag) |> retagged(entry)

  defp untag_item(scope, %Revix.Traces.Trace{} = trace, tag),
    do: Tags.untag_trace(scope, trace, tag)

  defp untag_item(scope, entry, tag),
    do: scope |> Tags.untag_entry(entry, tag) |> retagged(entry)

  # A saved entry federates its tags, so a change re-delivers it.
  defp retagged({:ok, _link}, entry), do: Tags.entry_retagged(entry)
  defp retagged(:ok, entry), do: Tags.entry_retagged(entry)
  defp retagged(_refused, _entry), do: :ok

  defp clear_search(socket), do: assign(socket, tag_query: "", tag_results: [])
end
