defmodule RevixWeb.BlockDialogComponent do
  @moduledoc """
  The owner's "Block…" dialog for a remote actor, shared by the LiveViews that
  show remote content. A trigger button opens it for an actor URI:

      <button phx-click="open" phx-target="#block-dialog" phx-value-uri={uri}>

  It offers the actor itself and each of its domains down to the registrable
  domain, plus an option to delete what's already stored. The LiveViews that
  use it are rendered inside controller pages, whose flash they can't reach,
  so the outcome is shown in the component's own status line.
  """
  use RevixWeb, :live_component

  alias Revix.Blocks
  alias Revix.People
  alias Revix.People.{Person, Scope}

  @impl true
  def mount(socket) do
    {:ok, socket |> close() |> assign(:status, nil)}
  end

  @impl true
  def handle_event("open", %{"uri" => uri}, socket) do
    {:noreply, open(socket, uri, blockable?(socket.assigns.current_scope, uri))}
  end

  def handle_event("open", _params, socket), do: {:noreply, socket}

  def handle_event("change", params, socket) do
    {:noreply,
     assign(socket, choice: params["choice"] || "user", purge: params["purge"] == "true")}
  end

  def handle_event("cancel", _params, socket), do: {:noreply, close(socket)}

  def handle_event("confirm", _params, socket) do
    {:noreply, confirm(socket, Scope.owner?(socket.assigns.current_scope))}
  end

  defp open(socket, uri, true) do
    assign(socket,
      target: uri,
      domains: Blocks.domain_options(uri),
      existing: Blocks.covering_block(uri),
      choice: "user",
      purge: false,
      error: nil,
      status: nil
    )
  end

  defp open(socket, _uri, false), do: socket

  defp confirm(%{assigns: %{target: target}} = socket, true) when is_binary(target) do
    socket.assigns
    |> block_attrs()
    |> create(socket.assigns.purge)
    |> confirmed(socket)
  end

  defp confirm(socket, _owner?), do: close(socket)

  defp create(nil, _purge?), do: {:error, :not_offered}
  defp create(attrs, purge?), do: Blocks.create_block(attrs, purge: purge?)

  defp confirmed({:ok, block}, socket) do
    send(self(), {:blocked, block})

    socket
    |> close()
    |> assign(:status, status_message(block, socket.assigns.purge))
  end

  defp confirmed({:error, :not_offered}, socket),
    do: assign(socket, :error, gettext("Choose one of the options above."))

  defp confirmed({:error, changeset}, socket),
    do: rejected(already_blocked?(changeset), changeset, socket)

  # What the owner asked for is already in place, so that isn't a failure.
  defp rejected(true, changeset, socket) do
    socket
    |> close()
    |> assign(
      :status,
      gettext("Already blocked: %{value}.", value: Ecto.Changeset.get_field(changeset, :value))
    )
  end

  defp rejected(false, changeset, socket), do: assign(socket, :error, error_message(changeset))

  defp already_blocked?(changeset),
    do: match?({_, [{:constraint, :unique} | _]}, changeset.errors[:value])

  # Only the actor itself or one of the domains offered for it can be blocked.
  defp block_attrs(%{choice: "user", target: target}),
    do: %{"kind" => "user", "value" => target}

  defp block_attrs(%{choice: "domain:" <> host, domains: domains}),
    do: domain_attrs(host, host in domains)

  defp block_attrs(_assigns), do: nil

  defp domain_attrs(host, true), do: %{"kind" => "domain", "value" => host}
  defp domain_attrs(_host, false), do: nil

  defp blockable?(scope, uri), do: Scope.owner?(scope) and remote_actor?(uri)

  defp remote_actor?(uri) when is_binary(uri) do
    String.starts_with?(uri, ["https://", "http://"]) and not local_person?(uri)
  end

  defp remote_actor?(_uri), do: false

  defp local_person?(uri),
    do: match?({:ok, %Person{origin: :local}}, People.get_person_by_uri(uri))

  defp close(socket) do
    assign(socket,
      target: nil,
      domains: [],
      existing: nil,
      choice: "user",
      purge: false,
      error: nil
    )
  end

  defp status_message(block, true),
    do:
      gettext("Blocked %{value}. Content already stored from them will be deleted shortly.",
        value: block.value
      )

  defp status_message(block, false), do: gettext("Blocked %{value}.", value: block.value)

  defp error_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&RevixWeb.CoreComponents.translate_error/1)
    |> Map.get(:value, [gettext("could not be blocked")])
    |> Enum.map_join(" ", &gettext("That %{error}.", error: &1))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <%!-- Always on the page, so screen readers announce the text when it changes. --%>
      <p id={"#{@id}-status"} role="status" class={["text-sm text-success", @status && "mt-2"]}>
        <.icon :if={@status} name="hero-no-symbol" class="size-4" /> {@status}
      </p>
      <.confirm_dialog
        id={"#{@id}-modal"}
        show={@target != nil}
        title={gettext("Block remote content")}
        on_cancel="cancel"
        on_confirm="confirm"
        confirm_label={if @purge, do: gettext("Block and delete content"), else: gettext("Block")}
        confirm_class="btn-error"
        target={@myself}
      >
        <form
          :if={@target}
          id={"#{@id}-form"}
          phx-change="change"
          phx-target={@myself}
          class="space-y-4 py-4"
        >
          <p class="text-sm text-base-content/70">
            {gettext("Activity from what you block is dropped from now on.")}
          </p>
          <p :if={@existing} id={"#{@id}-existing"} class="text-sm">
            <.icon name="hero-no-symbol" class="size-4" />
            <.sentence text={gettext("Already blocked (%{value}).", value: "%{value}")}>
              <:part name="value"><span class="break-all font-mono">{@existing.value}</span></:part>
            </.sentence>
          </p>
          <fieldset class="space-y-2">
            <legend class="mb-1 text-sm font-medium">{gettext("Block")}</legend>
            <label class="flex cursor-pointer items-start gap-3 rounded-lg p-2 transition hover:bg-base-200">
              <input
                type="radio"
                name="choice"
                value="user"
                checked={@choice == "user"}
                class="radio radio-sm mt-0.5"
              />
              <span class="min-w-0">
                {gettext("Only this person")}
                <span class="block break-all font-mono text-xs text-base-content/70">
                  {@target}
                </span>
              </span>
            </label>
            <label
              :for={host <- @domains}
              class="flex cursor-pointer items-start gap-3 rounded-lg p-2 transition hover:bg-base-200"
            >
              <input
                type="radio"
                name="choice"
                value={"domain:" <> host}
                checked={@choice == "domain:" <> host}
                class="radio radio-sm mt-0.5"
              />
              <span class="min-w-0">
                <.sentence text={gettext("Everyone on %{host}", host: "%{host}")}>
                  <:part name="host"><span class="break-all font-mono">{host}</span></:part>
                </.sentence>
                <span class="block text-xs text-base-content/70">{gettext("including its subdomains")}</span>
              </span>
            </label>
          </fieldset>
          <.input
            id={"#{@id}-purge"}
            type="checkbox"
            name="purge"
            value={@purge}
            label={gettext("Also delete content already stored from them")}
          />
          <p :if={@purge} id={"#{@id}-purge-warning"} class="-mt-2 text-sm text-error">
            {gettext("Deleted content can't be restored.")}
          </p>
          <p :if={@error} role="alert" class="text-sm text-error">{@error}</p>
        </form>
      </.confirm_dialog>
    </div>
    """
  end
end
