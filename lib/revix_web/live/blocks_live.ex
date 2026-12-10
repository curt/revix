defmodule RevixWeb.BlocksLive do
  use RevixWeb, :live_view

  alias Revix.Blocks
  alias Revix.Blocks.Block
  alias Revix.People

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Blocks"))
     |> assign(:pending_remove, nil)
     |> reset_form()
     |> load_blocks()}
  end

  @impl true
  def handle_event("validate", %{"block" => params} = all, socket) do
    changeset =
      Blocks.change_block(%Block{}, block_params(params)) |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign_form(changeset)
     |> assign(:typed_value, params["value"])
     |> assign_hints(changeset, params)
     |> assign(:purge, purge?(all))}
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
     |> reset_form()
     |> load_blocks()
     |> put_flash(:info, gettext("Blocked %{value}.", value: block.value))}
  end

  defp saved({:error, changeset}, socket) do
    {:noreply,
     socket |> assign_form(changeset) |> assign(:typed_value, changeset.params["value"])}
  end

  # Users first: a pasted person's URL as a domain block would cover their
  # whole server.
  defp reset_form(socket) do
    socket
    |> assign_form(Blocks.change_block(%Block{kind: :user}))
    |> assign(purge: false, typed_value: "", domain_hint: nil, unknown_person?: false)
  end

  # Advisory only: neither hint stops the block being added.
  defp assign_hints(socket, changeset, params) do
    kind = Ecto.Changeset.get_field(changeset, :kind)
    value = Ecto.Changeset.get_field(changeset, :value)
    valid? = changeset.errors[:value] == nil

    assign(socket,
      domain_hint: domain_hint(kind, valid?, URI.parse(params["value"] || ""), value),
      unknown_person?: unknown_person?(kind, valid?, value)
    )
  end

  # A URL with a path given as a domain block names its host for everyone on it.
  defp domain_hint(:domain, true, %URI{host: host, path: path}, value)
       when is_binary(host) and path not in [nil, "", "/"],
       do: value

  defp domain_hint(_kind, _valid?, _uri, _value), do: nil

  # A profile page's URL often differs from the account's URI, which is what a
  # user block matches.
  defp unknown_person?(:user, true, value),
    do: match?({:error, :not_found}, People.get_person_by_uri(value))

  defp unknown_person?(_kind, _valid?, _value), do: false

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

  defp block_kind_label(:user), do: gettext("User")
  defp block_kind_label(:domain), do: gettext("Domain")
end
