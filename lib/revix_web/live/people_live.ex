defmodule RevixWeb.PeopleLive do
  @moduledoc """
  The owner's people page: lists local people to change their roles or confirm
  their emails, and searches remote people read-only.
  """
  use RevixWeb, :live_view

  alias Revix.Ecto.Role
  alias Revix.People
  alias RevixWeb.PersonAuth

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("People"),
       pending_role: nil,
       pending_confirm: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(tab: tab(params["tab"]), q: query(params["q"]))
     |> load_people()}
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, push_patch(socket, to: ~p"/settings/people?#{[tab: "remote", q: q]}")}
  end

  def handle_event("request_role", %{"id" => id, "role" => role}, socket) do
    {:noreply, assign(socket, :pending_role, pending_role(find(socket, id), to_role(role)))}
  end

  def handle_event("cancel_role", _params, socket) do
    {:noreply, assign(socket, :pending_role, nil)}
  end

  # A second click can arrive after the first closed the dialog.
  def handle_event("confirm_role", _params, %{assigns: %{pending_role: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_role", _params, socket) do
    %{person: %{id: id}, role: role} = socket.assigns.pending_role

    result =
      with {:ok, person} <- People.get_local_person(id) do
        People.change_role(socket.assigns.current_scope, person, role)
      end

    {:noreply, socket |> assign(:pending_role, nil) |> role_changed(result) |> load_people()}
  end

  def handle_event("request_confirm", %{"id" => id}, socket) do
    {:noreply, assign(socket, :pending_confirm, find(socket, id))}
  end

  def handle_event("cancel_confirm", _params, socket) do
    {:noreply, assign(socket, :pending_confirm, nil)}
  end

  def handle_event("confirm_email", _params, %{assigns: %{pending_confirm: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_email", _params, socket) do
    result =
      with {:ok, person} <- People.get_local_person(socket.assigns.pending_confirm.id) do
        People.confirm_person_email(person)
      end

    {:noreply,
     socket |> assign(:pending_confirm, nil) |> email_confirmed(result) |> load_people()}
  end

  defp tab("remote"), do: :remote
  defp tab(_tab), do: :local

  defp query(q) when is_binary(q), do: q
  defp query(_q), do: ""

  defp load_people(%{assigns: %{tab: :local}} = socket),
    do: assign(socket, :people, People.list_local_people())

  defp load_people(%{assigns: %{tab: :remote, q: q}} = socket),
    do: assign(socket, :people, People.search_remote_people(q))

  defp find(socket, id), do: Enum.find(socket.assigns.people, &(&1.id == id))

  # Only the permitted roles; anything else opens no dialog.
  defp to_role(role), do: Enum.find(Role.values(), &(Atom.to_string(&1) == role))

  defp pending_role(nil, _role), do: nil
  defp pending_role(_person, nil), do: nil
  defp pending_role(person, role), do: %{person: person, role: role}

  # Closing their sockets makes open pages remount and check the new role.
  defp role_changed(socket, {:ok, {person, session_tokens}}) do
    PersonAuth.disconnect_sessions(session_tokens)

    put_flash(
      socket,
      :info,
      gettext("%{name} is now %{role}.", name: name(person), role: role_label(person.role))
    )
  end

  defp role_changed(socket, {:error, reason}), do: put_flash(socket, :error, error(reason))

  defp email_confirmed(socket, {:ok, person}),
    do: put_flash(socket, :info, gettext("Confirmed %{name}'s email.", name: name(person)))

  defp email_confirmed(socket, {:error, reason}), do: put_flash(socket, :error, error(reason))

  defp error(:not_found), do: gettext("That person no longer exists.")
  defp error(:self), do: gettext("You can't change your own role.")
  defp error(:forbidden), do: gettext("You no longer have permission to change roles.")
  defp error(:already_confirmed), do: gettext("That email is already confirmed.")

  defp name(person), do: person.display_name || person.username || person.email

  defp self?(scope, person), do: scope.person.id == person.id

  defp role_label(:owner), do: gettext("Owner")
  defp role_label(:contributor), do: gettext("Contributor")
  defp role_label(:user), do: gettext("User")

  defp role_action(:owner), do: gettext("Make owner")
  defp role_action(:contributor), do: gettext("Make contributor")
  defp role_action(:user), do: gettext("Make user")

  defp role_badge(:owner), do: "badge-primary"
  defp role_badge(:contributor), do: "badge-secondary"
  defp role_badge(:user), do: "badge-ghost"
end
