defmodule RevixWeb.ActivityComponents do
  @moduledoc """
  Function components for activity feed items: one row per checkin, post,
  draft, like, comment or note.
  """

  use Phoenix.Component

  use RevixWeb, :localized_routes
  use Gettext, backend: RevixWeb.Gettext
  import RevixWeb.LocalizedPaths, only: [localized_url: 1]
  import Phoenix.HTML, only: [raw: 1]
  import RevixWeb.CoreComponents, only: [icon: 1]
  import RevixWeb.EntryActionComponents, only: [visibility_badge: 1]
  import RevixWeb.PersonComponents, only: [activity_avatar: 1]
  import RevixWeb.View.Helpers, only: [format_local_date: 2, format_local_datetime: 3]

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
end
