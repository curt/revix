defmodule RevixWeb.Live.EntryDeletionTest do
  use ExUnit.Case, async: true

  alias Phoenix.LiveView.Socket
  alias Revix.Entries.Entry
  alias RevixWeb.Live.EntryDeletion

  test "a failed delete keeps the page, closes the dialog and says so" do
    socket = %Socket{assigns: %{__changed__: %{}, flash: %{}, pending_delete: true}}
    unpublished = %Entry{type: :post, published_at_utc: nil}

    socket =
      EntryDeletion.confirm(socket, unpublished, true, %{deleted: "Gone.", failed: "Kept."})

    refute socket.assigns.pending_delete
    assert socket.assigns.flash == %{"error" => "Kept."}
  end
end
