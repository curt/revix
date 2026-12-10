defmodule RevixWeb.TagEditLive do
  @moduledoc """
  Editing a tag: its name and content in one form, its slug in another, and
  deleting it. Only the tag's author may.
  """
  use RevixWeb, :live_view

  alias Revix.Tags
  alias Revix.Tags.Tag

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    id
    |> Tags.get_tag()
    |> mount_tag(socket)
  end

  defp mount_tag({:error, :not_found}, socket),
    do: {:ok, socket |> put_flash(:error, gettext("Tag not found.")) |> redirect(to: ~p"/")}

  defp mount_tag({:ok, tag}, socket) do
    socket.assigns.current_scope
    |> Tags.can_edit?(tag)
    |> mount_editable(tag, socket)
  end

  defp mount_editable(false, tag, socket) do
    {:ok,
     socket
     |> put_flash(:error, gettext("You are not allowed to edit this tag."))
     |> redirect(to: tag_path(tag))}
  end

  defp mount_editable(true, tag, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Edit %{name}", name: tag.name),
       tag: tag,
       pending_delete: false
     )
     |> assign(:form, tag |> Tag.update_changeset(%{}) |> to_form())
     |> assign(:slug_form, tag |> Tag.slug_changeset(%{}) |> to_form())}
  end

  @impl true
  def handle_event("save", %{"tag" => params}, socket) do
    socket.assigns.current_scope
    |> Tags.update_tag(socket.assigns.tag, Map.take(params, ["name", "content"]))
    |> after_save(socket, :form)
  end

  def handle_event("save_slug", %{"tag" => params}, socket) do
    socket.assigns.current_scope
    |> Tags.update_tag_slug(socket.assigns.tag, Map.take(params, ["slug"]))
    |> after_save(socket, :slug_form)
  end

  def handle_event("request_delete", _params, socket),
    do: {:noreply, assign(socket, :pending_delete, true)}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, :pending_delete, false)}

  def handle_event("confirm_delete", _params, socket) do
    socket.assigns.current_scope
    |> Tags.delete_tag(socket.assigns.tag)
    |> after_delete(socket)
  end

  defp after_delete({:ok, _tag}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, gettext("Tag deleted."))
     |> redirect(to: person_path(socket.assigns.current_scope.person))}
  end

  defp after_delete({:error, :not_found}, socket),
    do: {:noreply, socket |> put_flash(:error, gettext("Tag not found.")) |> redirect(to: ~p"/")}

  defp after_save({:ok, tag}, socket, _form) do
    {:noreply, socket |> put_flash(:info, gettext("Tag saved.")) |> redirect(to: tag_path(tag))}
  end

  defp after_save({:error, changeset}, socket, form),
    do: {:noreply, assign(socket, form, to_form(changeset))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      site={@site}
      current_path={@current_path}
    >
      <div class="mx-auto max-w-xl">
        <.header>
          {gettext("Edit tag")}
          <:actions>
            <.icon_link navigate={tag_path(@tag)} icon="hero-eye">{gettext("View")}</.icon_link>
          </:actions>
        </.header>

        <.form for={@form} id="tag-form" phx-submit="save">
          <.input field={@form[:name]} type="text" label={gettext("Name")} />
          <.input
            field={@form[:content]}
            type="textarea"
            label={gettext("Description")}
            placeholder={gettext("Optional. Markdown works here.")}
          />
          <.button type="submit" class="btn btn-primary">{gettext("Save")}</.button>
        </.form>

        <.form for={@slug_form} id="slug-form" phx-submit="save_slug" class="mt-8">
          <.input field={@slug_form[:slug]} type="text" label={gettext("Slug")} />
          <p class="-mt-1 mb-3 text-sm text-base-content/70">
            {gettext("The tag's name in its address. Links with the old slug still reach the tag.")}
          </p>
          <.button type="submit" class="btn">{gettext("Change slug")}</.button>
        </.form>

        <div class="mt-8">
          <button type="button" class="btn btn-error btn-outline" phx-click="request_delete">
            {gettext("Delete tag")}
          </button>
        </div>

        <.confirm_dialog
          id="confirm-delete-tag"
          show={@pending_delete}
          title={gettext("Delete this tag?")}
          on_cancel="cancel_delete"
          on_confirm="confirm_delete"
          confirm_label={gettext("Delete")}
          confirm_class="btn-error"
        >
          <p class="py-4">
            {gettext(
              "This removes “%{tag}” from every entry and trace that has it. The entries and traces are kept. It cannot be undone.",
              tag: @tag.name
            )}
          </p>
        </.confirm_dialog>
      </div>
    </Layouts.app>
    """
  end
end
