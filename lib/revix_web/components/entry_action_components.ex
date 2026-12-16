defmodule RevixWeb.EntryActionComponents do
  @moduledoc """
  The controls around an entry: visibility badge and toggle, likes and
  replies, publishing, and the owner's edit and delete actions.
  """

  use Phoenix.Component

  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext
  import RevixWeb.CoreComponents, only: [icon: 1, icon_link: 1, input: 1]

  alias Revix.People.Scope

  @doc """
  Renders a small badge indicating an entry's visibility.

  Only ever shown for the current viewer's own entries — other people's
  visibility is not public knowledge. With `icon_only`, the icon is always
  shown for own entries (globe included) and the label appears only in the
  hover tooltip; otherwise the badge appears just for non-public entries.
  """
  attr :visibility, :atom, default: :public
  attr :author_uri, :string, required: true
  attr :current_scope, :any, default: nil
  attr :icon_only, :boolean, default: false

  def visibility_badge(assigns) do
    ~H"""
    <span
      :if={entry_author?(@current_scope, @author_uri) and (@visibility != :public or @icon_only)}
      class="badge badge-sm badge-ghost gap-1 align-middle"
      title={visibility_label(@visibility)}
    >
      <.icon name={visibility_icon(@visibility)} class="w-3 h-3" />
      <span :if={not @icon_only}>{visibility_label(@visibility)}</span>
    </span>
    """
  end

  defp visibility_label(:private), do: gettext("Private")
  defp visibility_label(:followers), do: gettext("Followers")
  defp visibility_label(:instance), do: gettext("Instance")
  defp visibility_label(_), do: gettext("Public")

  defp visibility_icon(:private), do: "hero-lock-closed"
  defp visibility_icon(:followers), do: "hero-user-group"
  defp visibility_icon(:instance), do: "hero-server"
  defp visibility_icon(_), do: "hero-globe-alt"

  @doc """
  Segmented toggle for choosing an entry's visibility, styled like the
  dark/light theme toggle: a pill with a sliding highlight whose position is
  driven by the container's `data-visibility` attribute (pure CSS), plus a
  hidden input bound to the form field so the value submits with the form.

  `options` is a list of `{label, value, icon}` triples (see
  `RevixWeb.Live.EntryHelpers.visibility_options/0`). The `VisibilityToggle`
  JS hook moves the highlight on click and syncs the hidden input.
  """
  attr :field, Phoenix.HTML.FormField, required: true
  attr :options, :list, required: true, doc: "list of {label, value, icon} triples"

  def visibility_toggle(assigns) do
    assigns = assign(assigns, :value, to_string(assigns.field.value || "public"))

    ~H"""
    <div class="fieldset mb-2">
      <span id={"#{@field.id}-visibility-label"} class="label mb-1">{gettext("Visibility")}</span>
      <div role="group" aria-labelledby={"#{@field.id}-visibility-label"}>
        <div
          id={"#{@field.id}-visibility-toggle"}
          phx-hook="VisibilityToggle"
          data-visibility={@value}
          class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full"
        >
          <div class="absolute w-1/4 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-visibility=instance]_&]:left-1/4 [[data-visibility=followers]_&]:left-1/2 [[data-visibility=private]_&]:left-3/4 transition-[left]" />
          <%= for {label, value, icon} <- @options do %>
            <button
              type="button"
              data-visibility-option={value}
              aria-pressed={to_string(@value == value)}
              class="relative flex items-center justify-center gap-1 p-2 cursor-pointer w-1/4 aria-pressed:font-semibold aria-pressed:[&>svg]:opacity-100"
            >
              <.icon name={icon} class="size-4 opacity-75 hover:opacity-100" />
              <span class="text-xs">{label}</span>
            </button>
          <% end %>
          <%!-- Must live inside the hook element so the hook can sync its value on click --%>
          <.input field={@field} type="hidden" />
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Renders the Like button and the conversation for a show-entity page.

  The Like and Reply buttons sit side by side as wrapping flex items; the
  conversation's list of replies takes the full width below them.
  """
  attr :conn, :map, required: true
  attr :current_scope, :any, required: true
  attr :entry_uri, :string, required: true
  attr :entry_author_uri, :string, required: true
  attr :person_token, :any, required: true

  def entry_interactions(assigns) do
    ~H"""
    <div class="flex flex-wrap items-start gap-2 my-4">
      {live_render(@conn, RevixWeb.EntryLikeLive,
        id: "like-section",
        session:
          %{
            "entry_uri" => @entry_uri,
            "entry_author_uri" => @entry_author_uri,
            "person_token" => @person_token
          }
          |> Map.merge(RevixWeb.Live.Locale.session(@conn))
      )}
      {live_render(@conn, RevixWeb.ConversationLive,
        id: "conversation-section",
        session:
          %{
            "focus_uri" => @entry_uri,
            "person_token" => @person_token,
            "return_to" => Phoenix.Controller.current_path(@conn)
          }
          |> Map.merge(RevixWeb.Live.Locale.session(@conn))
      )}
    </div>
    """
  end

  @doc "The Publish button on a draft's show page, for its author only."
  attr :conn, :any, required: true
  attr :entry, :map, required: true
  attr :person_token, :string, default: nil

  def entry_publish(assigns) do
    ~H"""
    {live_render(@conn, RevixWeb.EntryPublishLive,
      id: "publish-section",
      session:
        %{"entry_id" => @entry.id, "person_token" => @person_token}
        |> Map.merge(RevixWeb.Live.Locale.session(@conn))
    )}
    """
  end

  @doc "Whether `scope`'s person wrote this unpublished entry."
  def own_draft?(scope, %{published_at_utc: nil, author_uri: uri}), do: entry_author?(scope, uri)
  def own_draft?(_scope, _entry), do: false

  @doc "Returns whether an entry has author or owner actions for this viewer."
  def entry_owner_actions?(scope, author_uri, has_images) do
    entry_author?(scope, author_uri) || (Scope.owner?(scope) && has_images)
  end

  defp entry_author?(%Scope{person: %{uri: uri}}, uri), do: true
  defp entry_author?(_scope, _author_uri), do: false

  @doc """
  Renders the owner/author actions (Edit, Re-transform photos) shown
  above the byline on a show-entity page.

  Renders nothing unless `current_scope` is present and is either the
  entry's author or an owner viewing an entry with images.
  """
  attr :current_scope, :any, required: true
  attr :entry_author_uri, :string, required: true
  attr :has_images, :boolean, required: true
  attr :edit_href, :string, required: true
  attr :retransform_href, :string, required: true
  attr :entry_label, :string, required: true

  def entry_owner_actions(assigns) do
    ~H"""
    <.icon_link
      :if={entry_author?(@current_scope, @entry_author_uri)}
      href={@edit_href}
      icon="hero-pencil-square"
    >
      {gettext("Edit")}
    </.icon_link>
    <.link
      :if={Scope.owner?(@current_scope) && @has_images}
      href={@retransform_href}
      method="post"
      data-confirm={retransform_confirm(@entry_label)}
      class="btn btn-soft p-2 no-underline"
    >
      {gettext("Re-transform photos")} <.icon name="hero-arrow-path" class="w-4 h-4" />
    </.link>
    """
  end

  defp retransform_confirm("checkin"),
    do:
      gettext(
        "Re-transform all photos in this check-in? This regenerates large, medium, and thumb versions from the originals."
      )

  defp retransform_confirm("post"),
    do:
      gettext(
        "Re-transform all photos in this post? This regenerates large, medium, and thumb versions from the originals."
      )
end
