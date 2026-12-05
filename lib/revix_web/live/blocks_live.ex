defmodule RevixWeb.BlocksLive do
  use RevixWeb, :live_view

  alias Revix.Blocks

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Blocks")
     |> assign(:pending_remove, nil)
     |> assign_form(Blocks.change_block())
     |> assign(:purge, false)
     |> load_blocks()}
  end

  @impl true
  def handle_event("validate", %{"block" => params} = all, socket) do
    changeset =
      Blocks.change_block(%Blocks.Block{}, block_params(params)) |> Map.put(:action, :validate)

    {:noreply, socket |> assign_form(changeset) |> assign(:purge, purge?(all))}
  end

  def handle_event("save", %{"block" => params} = all, socket) do
    params
    |> block_params()
    |> Blocks.create_block(purge: purge?(all))
    |> saved(socket)
  end

  def handle_event("request_remove", %{"id" => id}, socket) do
    {:noreply, assign(socket, :pending_remove, Blocks.get_block(id))}
  end

  def handle_event("cancel_remove", _params, socket) do
    {:noreply, assign(socket, :pending_remove, nil)}
  end

  def handle_event("confirm_remove", _params, socket) do
    remove(socket.assigns.pending_remove)

    {:noreply,
     socket
     |> assign(:pending_remove, nil)
     |> load_blocks()}
  end

  defp saved({:ok, block}, socket) do
    {:noreply,
     socket
     |> assign_form(Blocks.change_block())
     |> assign(:purge, false)
     |> load_blocks()
     |> put_flash(:info, "Blocked #{block.value}.")}
  end

  defp saved({:error, changeset}, socket), do: {:noreply, assign_form(socket, changeset)}

  # Only the permitted keys reach the changeset.
  defp block_params(params), do: Map.take(params, ["kind", "value"])

  defp purge?(params), do: params["purge"] == "true"

  # The block may already be gone, e.g. removed in another tab.
  defp remove(nil), do: :ok

  defp remove(block) do
    Blocks.delete_block(block)
    :ok
  rescue
    Ecto.StaleEntryError -> :ok
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset))

  defp load_blocks(socket), do: assign(socket, :blocks, Blocks.list_blocks())

  defp block_kind_label(:user), do: "User"
  defp block_kind_label(:domain), do: "Domain"
end
