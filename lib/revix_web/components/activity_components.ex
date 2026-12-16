defmodule RevixWeb.ActivityComponents do
  @moduledoc """
  Function components for activity feed items and the people, places, and
  actions shown with them.
  """

  use Phoenix.Component

  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext
  import RevixWeb.LocalizedPaths, only: [localized_url: 1]
  import Phoenix.HTML, only: [raw: 1]
  import RevixWeb.CoreComponents, only: [icon: 1, icon_link: 1, input: 1]
  import RevixWeb.View.Helpers, only: [format_local_date: 2, format_local_datetime: 3]

  alias Revix.People.Scope
  alias Revix.Snippet
  alias RevixWeb.Locale

  @snippet_max 120

  @doc """
  Renders the activity feed as a two-column grid: the author avatar on the
  left, and a stack of date, action line, and content snippet on the right.

  Each activity is a tagged tuple: `{:checkin, checkin}`, `{:post, post}`,
  `{:draft, entry}`, `{:like, like}`, `{:comment, comment}`, or `{:note, note}`
  (a top-level remote note by someone the viewer follows) — one row per
  event, sorted chronologically (see `Revix.ActivityFeed.group_activities/1`).

  When `has_more` is `true`, a sentinel element is rendered after the list with
  `phx-hook="InfiniteScroll"` and a "Load more" button; scrolling it into view
  or clicking the button pushes a `load_more` event to the parent LiveView.
  When it is `false`, the feed says it has reached the end. Omit `has_more`
  (defaults to `nil`) for feeds that don't support pagination, e.g. the
  unauthenticated static-template feed.
  """
  attr :activities, :list, required: true
  attr :excluded_tag_id, :string, default: nil
  attr :has_more, :boolean, default: nil
  attr :name, :string, default: nil, doc: "the feed's name, for its h-feed"
  attr :current_scope, :any, default: nil

  def activity_feed(assigns) do
    ~H"""
    <div class="my-4 h-feed">
      <data :if={@name} class="p-name" value={@name}></data>
      <ol class="flex flex-col gap-4">
        <li
          :for={activity <- @activities}
          class={["grid grid-cols-[2.5rem_1fr] gap-x-3", published?(activity) && "h-entry"]}
        >
          <.activity_avatar
            author={activity_author(activity)}
            width={8}
            mf2={published?(activity) && "p-author"}
            class="-my-1 -ml-1 py-1 pl-1 rounded-box transition-colors hover:bg-base-200"
          />
          <div class={[
            "relative flex flex-col gap-0.5 min-w-0 -mx-2 -my-1 px-2 py-1 rounded-box transition-colors",
            "has-[.activity-link]:hover:bg-base-200",
            "has-[.activity-link:focus-visible]:ring-2 has-[.activity-link:focus-visible]:ring-accent",
            "[&_a:not(.activity-link)]:relative [&_a:not(.activity-link)]:z-10"
          ]}>
            <div class="text-sm text-base-content/60">
              <.activity_timestamp_fields activity={activity} />
            </div>
            <div class="text-base">
              <%= case activity do %>
                <% {:checkin, checkin} -> %>
                  <.checkin_activity
                    checkin={checkin}
                    excluded_tag_id={@excluded_tag_id}
                    current_scope={@current_scope}
                  />
                <% {:post, post} -> %>
                  <.post_activity
                    post={post}
                    excluded_tag_id={@excluded_tag_id}
                    current_scope={@current_scope}
                  />
                <% {:draft, %{type: :checkin} = checkin} -> %>
                  <.draft_checkin_activity checkin={checkin} />
                <% {:draft, post} -> %>
                  <.draft_activity post={post} />
                <% {:like, like} -> %>
                  <.like_activity like={like} />
                <% {:comment, comment} -> %>
                  <.comment_activity comment={comment} />
                <% {:note, note} -> %>
                  <.remote_note_activity note={note} />
              <% end %>
            </div>
          </div>
        </li>
      </ol>
      <div
        :if={@has_more}
        id="activity-feed-sentinel"
        phx-hook="InfiniteScroll"
        class="my-6 flex flex-col items-center gap-2"
      >
        <button type="button" id="load-more" class="btn btn-ghost btn-sm">{gettext("Load more")}</button>
        <span
          id="activity-feed-status"
          role="status"
          phx-update="ignore"
          class="text-sm text-base-content/60"
        ></span>
      </div>
      <p
        :if={@has_more == false and @activities != []}
        id="activity-feed-end"
        tabindex="-1"
        class="my-6 text-center text-sm text-base-content/60"
      >
        {gettext("That's everything.")}
      </p>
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
  defp activity_author({:note, note}), do: note.author

  # Drafts are the author's own and not yet published, so they get no h-entry.
  defp published?({:draft, _entry}), do: false
  defp published?(_activity), do: true

  attr :activity, :any, required: true

  defp activity_timestamp_fields(%{activity: {:checkin, checkin}} = assigns) do
    assigns = assign(assigns, :checkin, checkin)

    ~H"""
    <.activity_timestamp
      :if={has_place_name?(@checkin)}
      local={@checkin.starts_at_local}
      tz={@checkin.starts_tz}
      utc={@checkin.starts_at_utc}
      class="dt-start"
    />
    <data
      :if={published = Map.get(@checkin, :published_at_utc)}
      class="dt-published"
      value={DateTime.to_iso8601(published)}
    ></data>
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
    <span class="badge badge-warning badge-sm">{gettext("Draft")}</span>
    <.draft_updated entry={@entry} />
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

  defp activity_timestamp_fields(%{activity: {:note, note}} = assigns),
    do: activity_timestamp_fields(%{assigns | activity: {:comment, note}})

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
  attr :excluded_tag_id, :string, default: nil
  attr :current_scope, :any, default: nil

  def checkin_activity(assigns) do
    ~H"""
    {gettext("checked into")}
    <%= if place_name = place_name(@checkin) do %>
      <a
        href={localized_url(@checkin.url)}
        class={["font-semibold hover:underline u-url p-name", primary_link()]}
      >
        {place_name}
      </a>
    <% else %>
      <.unplaced_checkin_name checkin={@checkin} />
    <% end %>
    <%= if @checkin.companions != [] do %>
      <div class="inline-block">
        <span class="text-sm italic">{gettext("with")}</span>
        <span class="inline-flex -space-x-2 align-middle">
          <%= for ep <- Enum.take(@checkin.companions, 5), ep.person do %>
            <.activity_avatar author={ep.person} width={5} mf2="p-category" />
          <% end %>
          <%= if length(@checkin.companions) > 5 do %>
            <span class="text-sm ml-1">+{length(@checkin.companions) - 5}</span>
          <% end %>
        </span>
      </div>
    <% end %>
    <.visibility_badge
      visibility={Map.get(@checkin, :visibility, :public)}
      author_uri={Map.get(@checkin, :author_uri)}
      current_scope={@current_scope}
    />
    <.entry_snippet entry={@checkin} />
    <RevixWeb.TagComponents.tag_chips
      tags={Map.get(@checkin, :tags)}
      excluded_tag_id={@excluded_tag_id}
      class="mt-1"
    />
    """
  end

  attr :checkin, :map, required: true

  defp unplaced_checkin_name(%{checkin: %{url: url}} = assigns) when is_binary(url) do
    ~H"""
    <a
      href={localized_url(@checkin.url)}
      class={["font-semibold hover:underline u-url p-name", primary_link()]}
    >
      {@checkin.name || gettext("somewhere")}
    </a>
    """
  end

  defp unplaced_checkin_name(assigns) do
    ~H"""
    <span class="font-semibold p-name">{@checkin.name || gettext("somewhere")}</span>
    """
  end

  # The row's main link: its ::after covers the row body, so a click anywhere
  # in it opens the entry. Other links in the row sit above it.
  defp primary_link, do: "activity-link after:absolute after:inset-0"

  @doc """
  Renders a single post activity item's content (the grid row body).
  """
  attr :post, :map, required: true
  attr :excluded_tag_id, :string, default: nil
  attr :current_scope, :any, default: nil

  def post_activity(assigns) do
    ~H"""
    {gettext("posted")}
    <a
      href={localized_url(@post.url)}
      class={["font-semibold hover:underline u-url p-name", primary_link()]}
    >
      {@post.name || gettext("a post")}
    </a>
    <.visibility_badge
      visibility={Map.get(@post, :visibility, :public)}
      author_uri={Map.get(@post, :author_uri)}
      current_scope={@current_scope}
    />
    <.entry_snippet entry={@post} />
    <RevixWeb.TagComponents.tag_chips
      tags={Map.get(@post, :tags)}
      excluded_tag_id={@excluded_tag_id}
      class="mt-1"
    />
    """
  end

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

  attr :post, :map, required: true

  def draft_activity(assigns) do
    ~H"""
    {gettext("drafted")}
    <a href={localized_url(@post.url)} class={["font-semibold hover:underline", primary_link()]}>
      {@post.name || gettext("a post")}
    </a>
    """
  end

  attr :checkin, :map, required: true

  def draft_checkin_activity(assigns) do
    ~H"""
    {gettext("drafted a check-in to")}
    <a
      href={~p"/checkins/#{@checkin.id}/edit"}
      class={["font-semibold hover:underline", primary_link()]}
    >
      {get_in(@checkin, [Access.key(:place), Access.key(:name)]) ||
        @checkin.name || gettext("somewhere")}
    </a>
    """
  end

  @doc """
  Renders a top-level remote note's row. It links to the note's page here,
  where it can be liked and replied to, rather than to its own server.
  """
  attr :note, :map, required: true

  def remote_note_activity(assigns) do
    ~H"""
    {gettext("posted")}
    <a href={~p"/notes/#{@note.id}"} class={["font-semibold hover:underline", primary_link()]}>
      {gettext("a note")}
    </a>
    <data :if={url = Map.get(@note, :url)} class="u-url" value={url}></data>
    <.entry_snippet entry={@note} />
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
    {gettext("liked")}
    <%= case @like.object do %>
      <% %{origin: :remote} = entry -> %>
        <.remote_activity_target entry={entry} class={["u-like-of", primary_link()]} />
      <% %{type: :note} = entry -> %>
        <a
          href={like_target_href(entry)}
          class={["font-semibold hover:underline u-like-of", primary_link()]}
        >
          {gettext("a reply")}
        </a>
      <% entry -> %>
        <%= if url = entry && like_target_href(entry) do %>
          <a href={url} class={["font-semibold hover:underline u-like-of", primary_link()]}>
            {like_target_label(entry)}
          </a>
        <% else %>
          <span class="font-semibold">{gettext("a check-in")}</span>
        <% end %>
    <% end %>
    """
  end

  @doc """
  Renders a single reply activity item's content (the grid row body).

  The link opens the reply's own conversation page. A reply to another reply
  shows the avatar of who it answers first: "replied to (avatar) about Place de Thessalie".
  """
  attr :comment, :map, required: true

  def comment_activity(assigns) do
    ~H"""
    <%= cond do %>
      <% match?(%{origin: :remote}, @comment.in_reply_to) -> %>
        {gettext("replied to")} <.remote_activity_target entry={@comment.in_reply_to} />
        <a
          :if={is_binary(@comment.id)}
          href={~p"/notes/#{@comment.id}"}
          class={[
            "ml-1 text-sm text-base-content/70 underline hover:text-base-content",
            primary_link()
          ]}
        >
          {gettext("View reply")}
        </a>
      <% root = comment_root_entry(@comment) -> %>
        <.comment_target
          parent_author={parent_note_author(@comment.in_reply_to)}
          comment_id={@comment.id}
          root={root}
        />
      <% true -> %>
        {gettext("replied to")}
        <.activity_avatar author={@comment.in_reply_to && @comment.in_reply_to.author} width={7} />
        <a
          :if={is_binary(@comment.id)}
          href={~p"/notes/#{@comment.id}"}
          class={["font-semibold hover:underline", primary_link()]}
        >
          {gettext("a reply")}
        </a>
    <% end %>
    <data :if={url = Map.get(@comment, :url)} class="u-url" value={url}></data>
    <data
      :if={url = @comment.in_reply_to && Map.get(@comment.in_reply_to, :url)}
      class="u-in-reply-to"
      value={url}
    ></data>
    <.entry_snippet entry={@comment} />
    """
  end

  attr :entry, :map, required: true
  attr :class, :any, default: nil

  defp remote_activity_target(assigns) do
    assigns = assign(assigns, :author, Map.get(assigns.entry, :author))

    ~H"""
    <a href={like_target_href(@entry)} class={["font-semibold hover:underline", @class]}>
      {remote_target_label(@entry)}
    </a>
    <span :if={match?(%{url: _}, @author)} class="whitespace-nowrap">
      {gettext("from")} <.activity_avatar author={@author} width={6} remote_badge />
    </span>
    """
  end

  attr :parent_author, :map, required: true
  attr :comment_id, :any, required: true
  attr :root, :map, required: true

  defp comment_target(%{parent_author: nil} = assigns) do
    ~H"""
    {gettext("replied to")} <.comment_root_label comment_id={@comment_id} root={@root} />
    """
  end

  defp comment_target(assigns) do
    ~H"""
    {gettext("replied to")} <.activity_avatar author={@parent_author} width={7} /> {gettext("about")}
    <.comment_root_label comment_id={@comment_id} root={@root} />
    """
  end

  attr :comment_id, :any, required: true
  attr :root, :map, required: true

  defp comment_root_label(%{comment_id: id} = assigns) when is_binary(id) do
    ~H"""
    <a href={~p"/notes/#{@comment_id}"} class={["font-semibold hover:underline", primary_link()]}>
      {comment_target_label(@root)}
    </a>
    """
  end

  defp comment_root_label(assigns) do
    ~H"""
    <span class="font-semibold">{comment_target_label(@root)}</span>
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

  @doc """
  A place as a nested `h-card` (for example the `p-location` of an entry):
  its name linked to its page, with its coordinates and address as hidden
  data.
  """
  attr :place, :map, required: true
  attr :class, :string, default: "p-location"

  def place_hcard(assigns) do
    assigns =
      assigns
      |> assign(:coordinates, place_coordinates(assigns.place))
      |> assign(:address, address_parts(assigns.place))

    ~H"""
    <span class={[@class, "h-card"]}>
      <a class="u-url p-name" href={localized_url(@place.url)}>{@place.name}</a>
      <%= if @coordinates do %>
        <data class="p-latitude" value={elem(@coordinates, 1)}></data>
        <data class="p-longitude" value={elem(@coordinates, 0)}></data>
      <% end %>
      <data :for={{class, value, _separator} <- @address} class={class} value={value}></data>
    </span>
    """
  end

  defp place_coordinates(%{coordinates: %Geo.Point{coordinates: coordinates}}), do: coordinates
  defp place_coordinates(_place), do: nil

  defp person_name(person), do: person.display_name || person.username || ""

  attr :entry, :map, required: true

  defp entry_snippet(assigns) do
    snippet = entry_snippet_text(assigns.entry)
    assigns = assign(assigns, :snippet, snippet)

    ~H"""
    <span :if={@snippet != ""} class="block text-sm text-base-content/70 mt-1 p-summary">
      {raw(@snippet)}
    </span>
    """
  end

  defp entry_snippet_text(%{content: content}) when is_binary(content) do
    content
    |> Snippet.snippify(@snippet_max)
    |> render_typography()
  end

  # A remote entry has no Markdown source, only the HTML its server sent.
  defp entry_snippet_text(%{content_html: html}) when is_binary(html) do
    html
    |> Snippet.snippify_html(@snippet_max)
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end

  defp entry_snippet_text(_entry), do: ""

  # The snippet is truncated plain text extracted from markdown before Earmark's
  # HTML render, so it still carries raw markdown punctuation (e.g. "---",
  # straight quotes) that `content_html` would already have converted to
  # typographic dashes/quotes. Round-trip it through Earmark the same way
  # `Entry.maybe_convert_content_to_html/1` does, then strip the wrapping tag.
  # Text Earmark can't render is escaped, never shown raw.
  defp render_typography(text) do
    case Revix.Markdown.to_safe_html(text) do
      {:ok, html} -> html |> String.trim_leading("<p>") |> String.trim_trailing("</p>")
      {:error, _} -> text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
    end
  end

  attr :local, :any, required: true
  attr :tz, :string, required: true
  attr :utc, :any, required: true
  attr :class, :string, default: "dt-published", doc: "the time's mf2 property"

  defp activity_timestamp(assigns) do
    assigns = assign(assigns, :iso, DateTime.to_iso8601(assigns.utc))

    ~H"""
    <time datetime={@iso} class={["not-italic", @class]}>
      {Calendar.strftime(@local, "%Y-%m-%d")} {format_local_datetime(@local, @tz, @utc)}
    </time>
    """
  end

  # A remote entry's page here is where people can see it and its replies.
  defp like_target_href(%{origin: :remote, id: id}) when is_binary(id),
    do: Locale.localize_path(~o"/notes/#{id}")

  defp like_target_href(object), do: object |> Map.get(:url) |> localized_url()

  defp remote_target_label(%{type: :note, in_reply_to_uri: nil}), do: gettext("a remote note")
  defp remote_target_label(%{type: :note}), do: gettext("a remote reply")

  defp remote_target_label(%{type: :post, name: name}) when is_binary(name) and name != "",
    do: gettext("a remote post, %{name}", name: name)

  defp remote_target_label(%{type: :post}), do: gettext("a remote post")

  defp remote_target_label(entry) do
    case place_name(entry) do
      nil -> gettext("a remote check-in")
      name -> gettext("a remote check-in at %{name}", name: name)
    end
  end

  defp like_target_label(%{type: :post, name: name}) when is_binary(name) and name != "",
    do: name

  defp like_target_label(%{type: :post}), do: gettext("a post")
  defp like_target_label(entry), do: place_name(entry) || gettext("a check-in")

  defp comment_root_entry(%{in_reply_to: %{type: :note} = parent}), do: comment_root_entry(parent)
  defp comment_root_entry(%{in_reply_to: %{type: _type} = entry}), do: entry
  defp comment_root_entry(_), do: nil

  defp parent_note_author(%{type: :note, author: %{} = author}), do: author
  defp parent_note_author(_parent), do: nil

  defp comment_target_label(%{type: :checkin, place: %{name: name}}) when is_binary(name),
    do: name

  defp comment_target_label(%{type: :checkin}), do: gettext("a check-in")

  defp comment_target_label(%{type: :post, name: name}) when is_binary(name) and name != "",
    do: name

  defp comment_target_label(%{type: :post}), do: gettext("a post")
  defp comment_target_label(_), do: gettext("an entry")

  defp place_name(%{place: %{name: name}}) when is_binary(name) and name != "", do: name
  defp place_name(_), do: nil

  defp has_place_name?(entry), do: not is_nil(place_name(entry))

  @doc """
  Renders a draft's "Updated" date. A draft with a zone (a checkin's
  `starts_tz`) shows the date in that zone. One without (a draft post) shows
  the UTC date, which the `LocalDate` hook, or `localizeDates` on a
  controller page, rewrites to the browser's zone; only the author sees drafts.
  """
  attr :entry, :map, required: true

  def draft_updated(assigns) do
    assigns = assign(assigns, :tz, Map.get(assigns.entry, :starts_tz))

    ~H"""
    {gettext("Updated")} <.draft_updated_time entry={@entry} tz={@tz} />
    """
  end

  attr :entry, :map, required: true
  attr :tz, :string, required: true

  defp draft_updated_time(%{tz: nil} = assigns) do
    ~H"""
    <time
      id={"draft-updated-#{@entry.id}"}
      datetime={DateTime.to_iso8601(@entry.updated_at)}
      data-local-date
      phx-hook="LocalDate"
    >{format_local_date(@entry.updated_at, nil)}</time>
    """
  end

  defp draft_updated_time(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@entry.updated_at)}>{format_local_date(
      @entry.updated_at,
      @tz
    )}</time>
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

  @address_parts [
    street_address: "p-street-address",
    locality: "p-locality",
    region: "p-region",
    postal_code: "p-postal-code",
    country_name: "p-country-name"
  ]

  @doc """
  A place's postal address as an `h-adr`, its parts separated by commas.
  Renders nothing when the place has no address.
  """
  attr :place, :map, required: true
  attr :class, :string, default: nil

  def place_address(assigns) do
    assigns = assign(assigns, :parts, address_parts(assigns.place))

    ~H"""
    <p :if={@parts != []} class={["p-adr h-adr", @class]}>
      <span :for={{class, value, separator} <- @parts}><span class={class}>{value}</span>{separator}</span>
    </p>
    """
  end

  # Each part but the last is followed by ", ", outside its p-* element so
  # the separator is not part of the property's value.
  defp address_parts(place) do
    parts =
      for {field, class} <- @address_parts, value = Map.get(place, field), do: {class, value}

    last = length(parts) - 1

    parts
    |> Enum.with_index()
    |> Enum.map(fn {{class, value}, i} -> {class, value, if(i < last, do: ", ")} end)
  end
end
