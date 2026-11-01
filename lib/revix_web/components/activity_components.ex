defmodule RevixWeb.ActivityComponents do
  use Phoenix.Component

  import Phoenix.HTML, only: [raw: 1]
  import RevixWeb.CoreComponents, only: [icon: 1, icon_link: 1, input: 1]
  import RevixWeb.View.Helpers, only: [format_local_datetime: 3]

  alias Revix.Snippet

  @snippet_max 120

  @doc """
  Renders the activity feed as a two-column grid: the author avatar on the
  left, and a stack of date, action line, and content snippet on the right.

  Each activity is a tagged tuple: `{:checkin, checkin}`, `{:post, post}`,
  `{:draft, entry}`, `{:like, like}`, or `{:comment, comment}` — one row per
  event, sorted chronologically (see `Revix.ActivityFeed.group_activities/1`).

  When `has_more` is `true`, a sentinel element is rendered after the list with
  `phx-hook="InfiniteScroll"`; scrolling it into view pushes a `load_more` event
  to the parent LiveView. Omit `has_more` (defaults to `false`) for feeds that
  don't support pagination, e.g. the unauthenticated static-template feed.
  """
  attr :activities, :list, required: true
  attr :has_more, :boolean, default: false

  def activity_feed(assigns) do
    ~H"""
    <div class="my-4">
      <ol class="flex flex-col gap-4">
        <li
          :for={activity <- @activities}
          class="grid grid-cols-[2.5rem_1fr] gap-x-3"
        >
          <.activity_avatar author={activity_author(activity)} width={8} />
          <div class="flex flex-col gap-0.5 min-w-0">
            <div class="text-sm text-base-content/60">
              <.activity_timestamp_fields activity={activity} />
            </div>
            <div class="text-base">
              <%= case activity do %>
                <% {:checkin, checkin} -> %>
                  <.checkin_activity checkin={checkin} />
                <% {:post, post} -> %>
                  <.post_activity post={post} />
                <% {:draft, %{type: :checkin} = checkin} -> %>
                  <.draft_checkin_activity checkin={checkin} />
                <% {:draft, post} -> %>
                  <.draft_activity post={post} />
                <% {:like, like} -> %>
                  <.like_activity like={like} />
                <% {:comment, comment} -> %>
                  <.comment_activity comment={comment} />
              <% end %>
            </div>
          </div>
        </li>
      </ol>
      <div :if={@has_more} id="activity-feed-sentinel" phx-hook="InfiniteScroll"></div>
    </div>
    """
  end

  # Returns the acting author for the avatar column. Used ahead of the per-type
  # case in `activity_feed/1` since the avatar is common to every row regardless
  # of activity type.
  defp activity_author({:checkin, checkin}), do: checkin.author
  defp activity_author({:post, post}), do: post.author
  defp activity_author({:draft, entry}), do: entry.author
  defp activity_author({:like, like}), do: like.author
  defp activity_author({:comment, comment}), do: comment.author

  attr :activity, :any, required: true

  defp activity_timestamp_fields(%{activity: {:checkin, checkin}} = assigns) do
    assigns = assign(assigns, :checkin, checkin)

    ~H"""
    <.activity_timestamp
      :if={has_place_name?(@checkin)}
      local={@checkin.starts_at_local}
      tz={@checkin.starts_tz}
      utc={@checkin.starts_at_utc}
    />
    """
  end

  defp activity_timestamp_fields(%{activity: {:post, post}} = assigns) do
    assigns = assign(assigns, :post, post)

    ~H"""
    <.activity_timestamp
      local={@post.published_at_local}
      tz={@post.published_tz}
      utc={@post.published_at_utc}
    />
    """
  end

  defp activity_timestamp_fields(%{activity: {:draft, entry}} = assigns) do
    assigns = assign(assigns, :entry, entry)

    ~H"""
    <span class="badge badge-warning badge-sm">Draft</span>
    Updated {Calendar.strftime(@entry.updated_at, "%Y-%m-%d")}
    """
  end

  defp activity_timestamp_fields(%{activity: {:like, like}} = assigns) do
    assigns = assign(assigns, :like, like)

    ~H"""
    <.activity_timestamp
      local={@like.published_at_local}
      tz={@like.published_tz}
      utc={@like.published_at_utc}
    />
    """
  end

  defp activity_timestamp_fields(%{activity: {:comment, comment}} = assigns) do
    assigns = assign(assigns, :comment, comment)

    ~H"""
    <.activity_timestamp
      local={@comment.published_at_local}
      tz={@comment.published_tz}
      utc={@comment.published_at_utc}
    />
    """
  end

  @doc """
  Renders a single checkin activity item's content (the grid row body).
  """
  attr :checkin, :map, required: true

  def checkin_activity(assigns) do
    ~H"""
    checked into
    <%= if place_name = place_name(@checkin) do %>
      <a href={@checkin.url} class="font-semibold hover:underline">
        {place_name}
      </a>
    <% else %>
      <span class="font-semibold">{@checkin.name || "somewhere"}</span>
    <% end %>
    <%= if @checkin.companions != [] do %>
      <div class="inline-block">
        <span class="text-sm italic">with</span>
        <span class="inline-flex -space-x-2 align-middle">
          <%= for ep <- Enum.take(@checkin.companions, 5), ep.person do %>
            <.activity_avatar author={ep.person} width={5} />
          <% end %>
          <%= if length(@checkin.companions) > 5 do %>
            <span class="text-sm ml-1">+{length(@checkin.companions) - 5}</span>
          <% end %>
        </span>
      </div>
    <% end %>
    <.visibility_badge visibility={Map.get(@checkin, :visibility, :public)} />
    <.entry_snippet entry={@checkin} />
    """
  end

  @doc """
  Renders a single post activity item's content (the grid row body).
  """
  attr :post, :map, required: true

  def post_activity(assigns) do
    ~H"""
    posted
    <a href={@post.url} class="font-semibold hover:underline">
      {@post.name || "a post"}
    </a>
    <.visibility_badge visibility={Map.get(@post, :visibility, :public)} />
    <.entry_snippet entry={@post} />
    """
  end

  @doc """
  Renders a small badge indicating a post's visibility when it is not public.
  """
  attr :visibility, :atom, default: :public

  def visibility_badge(assigns) do
    ~H"""
    <span
      :if={@visibility != :public}
      class="badge badge-sm badge-ghost gap-1 align-middle"
      title={visibility_label(@visibility)}
    >
      <.icon name={visibility_icon(@visibility)} class="w-3 h-3" />
      {visibility_label(@visibility)}
    </span>
    """
  end

  defp visibility_label(:private), do: "Private"
  defp visibility_label(:followers), do: "Followers"
  defp visibility_label(:instance), do: "Instance"
  defp visibility_label(_), do: "Public"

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
  attr :label, :string, default: "Visibility"

  def visibility_toggle(assigns) do
    assigns = assign(assigns, :value, to_string(assigns.field.value || "public"))

    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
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
      </label>
    </div>
    """
  end

  attr :post, :map, required: true

  def draft_activity(assigns) do
    ~H"""
    drafted
    <a href={@post.url} class="font-semibold hover:underline">
      {@post.name || "a post"}
    </a>
    """
  end

  attr :checkin, :map, required: true

  def draft_checkin_activity(assigns) do
    ~H"""
    drafted a checkin to
    <a href={"/checkins/#{@checkin.id}/edit"} class="font-semibold hover:underline">
      {get_in(@checkin, [Access.key(:place), Access.key(:name)]) ||
        @checkin.name || "somewhere"}
    </a>
    """
  end

  @doc """
  Renders a single like activity item's content (the grid row body).
  """
  attr :like, :map, required: true

  def like_activity(assigns) do
    ~H"""
    <span aria-hidden="true">
      <.icon name="hero-heart-solid" class="w-4 h-4 inline text-error" />
    </span>
    <%= if @like.object && @like.object.type == :note do %>
      liked
      <a href={@like.object.url} class="font-semibold hover:underline">
        a comment
      </a>
    <% else %>
      liked
      <%= if place_name = place_name(@like.object) do %>
        <a href={@like.object.url} class="font-semibold hover:underline">
          {place_name}
        </a>
      <% else %>
        <span class="font-semibold">a checkin</span>
      <% end %>
    <% end %>
    """
  end

  @doc """
  Renders a single comment activity item's content (the grid row body).
  """
  attr :comment, :map, required: true

  def comment_activity(assigns) do
    ~H"""
    <%= if root = comment_root_entry(@comment) do %>
      commented on
      <%= if href = comment_target_href(root, @comment.id) do %>
        <a href={href} class="font-semibold hover:underline">
          {comment_target_label(root)}
        </a>
      <% else %>
        <span class="font-semibold">{comment_target_label(root)}</span>
      <% end %>
    <% else %>
      replied to
      <.activity_avatar author={@comment.in_reply_to && @comment.in_reply_to.author} width={7} />
    <% end %>
    <.entry_snippet entry={@comment} />
    """
  end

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
  Renders a place search result's name, leading with its preferred
  (e.g. English) name when one differs from the local name.
  """
  attr :place, :map, required: true

  def place_result_name(%{place: %{preferred_name: preferred}} = assigns)
      when is_binary(preferred) do
    ~H"""
    <span class="font-medium">{@place.preferred_name}</span>
    <span class="text-base-content/60">({@place.name})</span>
    """
  end

  def place_result_name(assigns) do
    ~H"""
    <span class="font-medium">{@place.name}</span>
    """
  end

  @doc """
  Renders an author avatar linked to their profile.

  Renders nothing when `author` is nil.
  """
  attr :author, :map, default: nil
  attr :width, :integer, default: 8

  def activity_avatar(assigns) do
    ~H"""
    <%= if @author do %>
      <a
        href={@author.url}
        aria-label={@author.display_name || @author.username || "author profile"}
        title={@author.display_name || @author.username}
        class="inline-block shrink-0 rounded-full focus:outline-none focus-visible:ring-2 focus-visible:ring-accent"
      >
        <div class="avatar">
          <div class={"w-#{@width} rounded-full"}>
            <.avatar_image person={@author} />
          </div>
        </div>
      </a>
    <% end %>
    """
  end

  attr :entry, :map, required: true

  defp entry_snippet(assigns) do
    snippet = entry_snippet_text(assigns.entry)
    assigns = assign(assigns, :snippet, snippet)

    ~H"""
    <span :if={@snippet != ""} class="block text-sm text-base-content/70 mt-1">{raw(@snippet)}</span>
    """
  end

  defp entry_snippet_text(%{content: content}) when is_binary(content) do
    content
    |> Snippet.snippify(@snippet_max)
    |> render_typography()
  end

  defp entry_snippet_text(_entry), do: ""

  # The snippet is truncated plain text extracted from markdown before Earmark's
  # HTML render, so it still carries raw markdown punctuation (e.g. "---",
  # straight quotes) that `content_html` would already have converted to
  # typographic dashes/quotes. Round-trip it through Earmark the same way
  # `Entry.maybe_convert_content_to_html/1` does, then strip the wrapping tag.
  defp render_typography(text) do
    case Revix.Markdown.to_safe_html(text) do
      {:ok, html} -> html |> String.trim_leading("<p>") |> String.trim_trailing("</p>")
      {:error, _} -> text
    end
  end

  attr :local, :any, required: true
  attr :tz, :string, required: true
  attr :utc, :any, required: true

  defp activity_timestamp(assigns) do
    assigns = assign(assigns, :iso, DateTime.to_iso8601(assigns.utc))

    ~H"""
    <time datetime={@iso} class="not-italic">
      {Calendar.strftime(@local, "%Y-%m-%d")} {format_local_datetime(@local, @tz, @utc)}
    </time>
    """
  end

  defp comment_root_entry(%{in_reply_to: %{type: :note} = parent}), do: comment_root_entry(parent)
  defp comment_root_entry(%{in_reply_to: %{type: _type} = entry}), do: entry
  defp comment_root_entry(_), do: nil

  defp comment_target_href(%{url: url}, comment_id)
       when is_binary(url) and is_binary(comment_id),
       do: "#{url}#comment-#{comment_id}"

  defp comment_target_href(_, _), do: nil

  defp comment_target_label(%{type: :checkin, place: %{name: name}}) when is_binary(name),
    do: name

  defp comment_target_label(%{type: :checkin}), do: "a checkin"

  defp comment_target_label(%{type: :post, name: name}) when is_binary(name) and name != "",
    do: name

  defp comment_target_label(%{type: :post}), do: "a post"
  defp comment_target_label(_), do: "an entry"

  defp place_name(%{place: %{name: name}}) when is_binary(name) and name != "", do: name
  defp place_name(_), do: nil

  defp has_place_name?(entry), do: not is_nil(place_name(entry))

  @doc """
  Renders the Likes and Comments sections for a show-entity page.

  For unauthenticated users the two sections sit inline as wrapping flex
  items; authenticated users get the full stacked layout each LiveView
  renders internally.
  """
  attr :conn, :map, required: true
  attr :current_scope, :any, required: true
  attr :entry_uri, :string, required: true
  attr :entry_author_uri, :string, required: true
  attr :person_token, :any, required: true

  def entry_interactions(assigns) do
    ~H"""
    <div class={if @current_scope, do: "my-4", else: "flex flex-wrap items-start gap-2 my-4"}>
      {live_render(@conn, RevixWeb.EntryLikeLive,
        id: "like-section",
        session: %{
          "entry_uri" => @entry_uri,
          "entry_author_uri" => @entry_author_uri,
          "person_token" => @person_token
        }
      )}
      {live_render(@conn, RevixWeb.CommentSectionLive,
        id: "comment-section",
        session: %{
          "checkin_uri" => @entry_uri,
          "person_token" => @person_token,
          "return_to" => Phoenix.Controller.current_path(@conn)
        }
      )}
    </div>
    """
  end

  @doc """
  Renders the owner/author action bar (Edit, Re-transform photos) shown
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
    <%= if @current_scope &&
             (@current_scope.person.uri == @entry_author_uri ||
                (Revix.People.Scope.owner?(@current_scope) && @has_images)) do %>
      <div class="my-4 flex flex-wrap gap-2">
        <%= if @current_scope.person.uri == @entry_author_uri do %>
          <.icon_link href={@edit_href} icon="hero-pencil-square">
            Edit
          </.icon_link>
        <% end %>
        <%= if Revix.People.Scope.owner?(@current_scope) && @has_images do %>
          <.link
            href={@retransform_href}
            method="post"
            data-confirm={"Re-transform all photos in this #{@entry_label}? This regenerates large, medium, and thumb versions from the originals."}
            class="btn btn-soft p-2 no-underline"
          >
            Re-transform photos <.icon name="hero-arrow-path" class="w-4 h-4" />
          </.link>
        <% end %>
      </div>
    <% end %>
    """
  end

  @doc """
  An "OSM" badge linking a place to its OpenStreetMap object. Renders nothing
  for a place with no OSM type and id.
  """
  attr :place, :map, required: true

  def osm_link(%{place: %{osm_type: type, osm_id: id}} = assigns)
      when not is_nil(type) and not is_nil(id) do
    ~H"""
    <a
      href={"https://www.openstreetmap.org/#{@place.osm_type}/#{@place.osm_id}"}
      target="_blank"
      rel="noopener"
      class="badge badge-ghost my-2"
    >
      <.icon name="hero-map" class="w-3 h-3 mr-1" /> OSM
    </a>
    """
  end

  def osm_link(assigns), do: ~H""
end
