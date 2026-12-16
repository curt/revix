defmodule RevixWeb.PersonComponents do
  @moduledoc """
  People as feeds and pages show them: avatars, avatar stacks, a
  profile header, and their h-card markup.
  """

  use Phoenix.Component

  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext
  import RevixWeb.LocalizedPaths, only: [localized_url: 1]
  import Phoenix.HTML, only: [raw: 1]
  import RevixWeb.CoreComponents, only: [icon: 1]

  @doc """
  Renders a person's avatar `<img>`.

  `Revix.Uploaders.Avatar`'s only version, `:thumb`, is always a 64x64 crop
  regardless of source image, so `width`/`height` are hardcoded here rather
  than measured — see GH issue 107.
  """
  attr :person, :map, required: true
  attr :alt, :string, default: nil
  attr :class, :string, default: nil

  def avatar_image(assigns) do
    ~H"""
    <img
      src={Revix.Uploaders.Avatar.url({@person.avatar, @person}, :thumb)}
      alt={@alt || avatar_alt(@person)}
      class={@class}
      width="64"
      height="64"
    />
    """
  end

  defp avatar_alt(person), do: person.display_name || person.username || ""

  @doc """
  Renders an author avatar linked to their profile.

  Renders nothing when `author` is nil.
  """
  attr :author, :map, default: nil
  attr :width, :integer, default: 8

  attr :mf2, :any,
    default: nil,
    doc: ~s(a property, e.g. "p-author", to mark the avatar as that h-card property)

  attr :remote_badge, :boolean, default: false
  attr :class, :string, default: "rounded-full", doc: "the link's shape and hover classes"

  def activity_avatar(assigns) do
    ~H"""
    <%= if @author do %>
      <a
        href={localized_url(@author.url)}
        aria-label={@author.display_name || @author.username || gettext("author profile")}
        title={@author.display_name || @author.username}
        class={[
          "inline-block shrink-0 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent",
          @class,
          @mf2 && "#{@mf2} h-card"
        ]}
      >
        <div class="avatar relative align-middle">
          <div class={"w-#{@width} rounded-full"}>
            <.avatar_image person={@author} class={@mf2 && "u-photo"} />
          </div>
          <span
            :if={@remote_badge}
            class="absolute -bottom-0.5 -right-0.5 flex size-3.5 items-center justify-center rounded-full bg-base-100 text-base-content ring-1 ring-base-300"
            aria-hidden="true"
          >
            <.icon name="hero-globe-alt" class="size-2.5" />
          </span>
        </div>
        <%= if @mf2 do %>
          <data class="p-name" value={person_name(@author)}></data>
          <data class="u-url" value={@author.url}></data>
        <% end %>
      </a>
    <% end %>
    """
  end

  @doc """
  Renders overlapping avatars for the first `max` authors, in the order given,
  then a `+N` chip for the rest. Missing authors are skipped. Unlinked, the
  avatars are decorative images, so the stack can sit inside a button.
  """
  attr :id, :string, required: true
  attr :authors, :list, required: true
  attr :max, :integer, default: 5
  attr :linked, :boolean, default: true

  def avatar_stack(assigns) do
    authors = Enum.reject(assigns.authors, &is_nil/1)

    assigns
    |> assign(:shown, Enum.take(authors, assigns.max))
    |> assign(:overflow, length(authors) - assigns.max)
    |> render_avatar_stack()
  end

  defp render_avatar_stack(%{shown: []} = assigns), do: ~H""

  defp render_avatar_stack(assigns) do
    ~H"""
    <span id={@id} class="inline-flex items-center -space-x-2">
      <span :for={author <- @shown} class="inline-flex rounded-full ring-2 ring-base-100">
        <%= if @linked do %>
          <.activity_avatar author={author} width={6} />
        <% else %>
          <.avatar_image person={author} alt="" class="w-6 h-6 rounded-full" />
        <% end %>
      </span>
      <span
        :if={@overflow > 0}
        data-overflow
        aria-label={gettext("and %{count} more", count: @overflow)}
        class="inline-flex items-center justify-center min-w-6 h-6 px-1 rounded-full ring-2 ring-base-100 bg-base-300 text-xs font-semibold"
      >
        +{@overflow}
      </span>
    </span>
    """
  end

  @doc """
  A person page's heading and profile as properties of the page's `h-card`:
  name, nickname, urls, photo, and summary. The caller marks the enclosing
  element `h-card`.
  """
  attr :person, :map, required: true
  slot :actions

  def person_profile(assigns) do
    ~H"""
    <RevixWeb.CoreComponents.detail_header title_class="p-name">
      {@person.display_name || @person.username || gettext("Someone")}
      <:actions :if={@actions != []}>{render_slot(@actions)}</:actions>
    </RevixWeb.CoreComponents.detail_header>
    <data :if={@person.username} class="p-nickname" value={@person.username}></data>
    <data class="u-url" value={@person.url}></data>
    <data class="u-uid" value={@person.uri}></data>
    <data class="u-photo" value={RevixWeb.CanonicalRoutes.avatar_url(@person)}></data>
    <div :if={@person.summary_html} class="my-4 text-lg text-base-content/70 line-clamp-3 p-note">
      {raw(@person.summary_html)}
    </div>
    """
  end

  @doc """
  An entry's author as a `p-author h-card`: their name, linked to their
  profile. Renders nothing when `author` is nil.
  """
  attr :author, :map, default: nil

  def author_hcard(assigns) do
    ~H"""
    <span :if={@author} class="p-author h-card">
      <a class="u-url p-name" href={localized_url(@author.url)}>{person_name(@author)}</a>
    </span>
    """
  end

  defp person_name(person), do: person.display_name || person.username || ""
end
