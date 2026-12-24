defmodule RevixWeb.ConversationComponents do
  @moduledoc """
  How `RevixWeb.ConversationLive` draws a conversation: its rows, their
  headers, bodies and actions, the reply dialog, and the helpers they share.
  """
  use RevixWeb, :html

  alias Revix.Entries.Entry
  alias Revix.Entries.InlineImages
  alias Revix.People.Scope
  alias RevixWeb.EntryPhotoComponents
  alias RevixWeb.Locale

  @max_images 4
  @row_action "btn btn-ghost btn-sm gap-1 max-sm:min-h-11 max-sm:min-w-11"

  @doc "How many photos a note may carry."
  def max_images, do: @max_images

  def sign_in_path(nil), do: Locale.localize_path(~o"/people/signin")

  def sign_in_path(return_to),
    do: Locale.localize_path(~o"/people/signin?#{[return_to: return_to]}")

  # A local checkin or post shows itself on its own page; here only its
  # replies. Everything else is shown in focus.
  def note_focus?(%{root: %{uri: uri, origin: :local}, focus: %{uri: uri}}), do: false
  def note_focus?(_assigns), do: true

  # A remote root has no page on its own server we want to send people to;
  # its local /notes page shows it with its replies.
  def root_href(%Entry{origin: :remote, id: id}), do: Locale.localize_path(~o"/notes/#{id}")
  def root_href(%Entry{url: url}), do: url

  def unique_authors(notes) do
    notes
    |> Enum.filter(&is_nil(&1.tombstoned_at))
    |> Enum.map(& &1.author)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
  end

  def own?(%{author_uri: uri}, %Scope{person: %{uri: uri}}), do: true
  def own?(_note, _scope), do: false

  defp edit_slots_left?(note, removed_ids) do
    kept = Enum.reject(note.entry_images, &MapSet.member?(removed_ids, &1.image_id))
    length(kept) < @max_images
  end

  defp submittable?(composer, content, uploads),
    do: not uploading?(uploads) and ready?(composer, content, uploads)

  defp ready?(%{mode: :edit}, _content, _uploads), do: true

  defp ready?(_composer, content, uploads) do
    String.trim(content || "") != "" or pending_uploads?(uploads)
  end

  def uploading?(%{images: %{entries: entries}}), do: Enum.any?(entries, &(not &1.done?))
  def uploading?(_uploads), do: false

  def pending_uploads?(%{images: %{entries: [_ | _]}}), do: true
  def pending_uploads?(_uploads), do: false

  defp limit_attrs(nil), do: []
  defp limit_attrs(max), do: [maxlength: max, "aria-describedby": "composer-remaining"]

  defp submit_label(composer, uploads), do: submit_label_for(composer.mode, uploading?(uploads))

  defp submit_label_for(_mode, true), do: gettext("Uploading…")
  defp submit_label_for(:edit, false), do: gettext("Save")
  defp submit_label_for(:reply, false), do: gettext("Reply")

  defp with_count(label, 0, _kind), do: label

  defp with_count(label, count, :replies),
    do: count_label(label, ngettext("1 reply", "%{count} replies", count))

  defp with_count(label, count, :likes),
    do: count_label(label, ngettext("1 like", "%{count} likes", count))

  defp count_label(label, count), do: gettext("%{label}, %{count}", label: label, count: count)

  defp remaining(nil, _content), do: nil
  defp remaining(max, content), do: max - String.length(content || "")

  defp upload_error_to_string(:too_large), do: gettext("File is too large (max 20MB)")
  defp upload_error_to_string(:too_many_files), do: gettext("Too many files (max 4)")
  defp upload_error_to_string(:not_accepted), do: gettext("File type not accepted")
  defp upload_error_to_string(err), do: gettext("Upload error: %{error}", error: inspect(err))

  def unusable_photos,
    do: gettext("Your photo couldn't be used, and a reply needs words or a photo.")

  defp like_label(true, name), do: gettext("Unlike reply by %{name}", name: name)
  defp like_label(false, name), do: gettext("Like reply by %{name}", name: name)

  defp composer_title(:edit), do: gettext("Edit reply")
  defp composer_title(_mode), do: gettext("Reply")

  @doc false
  def author_name(nil, uri), do: remote_handle(uri)
  def author_name(author, _uri), do: author.display_name || author.username || gettext("Someone")

  @doc false
  def author_handle(nil, _uri), do: nil
  def author_handle(%{origin: :remote, uri: uri}, _uri), do: remote_handle(uri)
  def author_handle(%{username: nil}, _uri), do: nil
  def author_handle(%{username: username}, _uri), do: "@#{username}"

  defp remote_handle(nil), do: gettext("Unknown")

  defp remote_handle(uri) do
    parsed = URI.parse(uri)
    username = parsed.path |> to_string() |> Path.basename()
    if parsed.host, do: "@#{username}@#{parsed.host}", else: uri
  end

  # Components

  attr :author, :map, default: nil
  attr :author_uri, :string, default: nil
  attr :width, :integer, default: 8

  def note_avatar(%{author: nil} = assigns) do
    ~H"""
    <div class="avatar avatar-placeholder shrink-0" title={remote_handle(@author_uri)}>
      <div class={"w-#{@width} rounded-full bg-neutral text-neutral-content flex items-center justify-center"}>
        <.icon name="hero-user" class="w-1/2 h-1/2" />
      </div>
    </div>
    """
  end

  def note_avatar(assigns) do
    ~H"""
    <.activity_avatar author={@author} width={@width} />
    """
  end

  # For use inside another link, where the profile link of `note_avatar/1`
  # can't nest.
  attr :author, :map, default: nil

  def unlinked_avatar(%{author: nil} = assigns) do
    ~H"""
    <span class="w-6 h-6 shrink-0 rounded-full bg-neutral text-neutral-content flex items-center justify-center">
      <.icon name="hero-user" class="w-3 h-3" />
    </span>
    """
  end

  def unlinked_avatar(assigns) do
    ~H"""
    <.avatar_image person={@author} alt="" class="w-6 h-6 shrink-0 rounded-full" />
    """
  end

  @doc false
  attr :root, :map, required: true

  def root_summary(%{root: %{type: :checkin}} = assigns) do
    ~H"""
    {gettext("checked in at")}
    <span class="font-semibold">{(@root.place && @root.place.name) || gettext("a place")}</span>
    """
  end

  def root_summary(%{root: %{name: name}} = assigns) when is_binary(name) and name != "" do
    ~H"""
    {gettext("posted")} <span class="font-semibold">{@root.name}</span>
    """
  end

  def root_summary(assigns) do
    ~H"""
    {gettext("posted")}
    """
  end

  attr :row, :map, required: true
  attr :root, :map, required: true
  attr :focus_uri, :string, required: true
  attr :current_scope, :any, required: true
  attr :liked_uris, :any, required: true
  attr :blocked_uris, :any, default: MapSet.new()
  attr :like_counts, :map, required: true
  attr :reply_counts, :map, required: true

  def note_row(%{row: %{note: %{tombstoned_at: ts}}} = assigns) when not is_nil(ts) do
    ~H"""
    <li
      id={"note-#{@row.note.id}"}
      tabindex="-1"
      class={[
        "flex gap-3 px-4 py-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent",
        !@row.follows_parent? && "border-t border-base-300"
      ]}
      data-tombstoned
    >
      <div class="flex flex-col items-center">
        <div class="w-8 h-8 rounded-full bg-base-200"></div>
        <div :if={@row.connects_next?} class="w-0.5 grow bg-base-300 mt-1 -mb-3" data-thread-line>
        </div>
      </div>
      <p class="text-sm italic text-base-content/60 py-1">{gettext("This reply was deleted.")}</p>
    </li>
    """
  end

  def note_row(assigns) do
    assigns =
      assign(assigns,
        note: assigns.row.note,
        own?: own?(assigns.row.note, assigns.current_scope)
      )

    ~H"""
    <li
      id={"note-#{@note.id}"}
      tabindex="-1"
      class={[
        "flex gap-3 px-4 py-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent",
        !@row.follows_parent? && "border-t border-base-300",
        @own? && "bg-accent/5"
      ]}
      data-own={to_string(@own?)}
    >
      <div class="flex flex-col items-center">
        <.note_avatar author={@note.author} author_uri={@note.author_uri} width={8} />
        <div :if={@row.connects_next?} class="w-0.5 grow bg-base-300 mt-1 -mb-3" data-thread-line>
        </div>
      </div>
      <div class="min-w-0 grow">
        <p
          :if={replying_to_shown?(@row, @focus_uri)}
          class="text-xs text-base-content/60 mb-0.5"
          data-replying-to
        >
          <.icon name="hero-arrow-uturn-left" class="w-3 h-3" /> {gettext("replying to")}
          <a href={"#note-#{@note.in_reply_to.id}"}>
            {author_name(@note.in_reply_to.author, @note.in_reply_to.author_uri)}
          </a>
        </p>
        <.note_header note={@note} root={@root} />
        <.note_body note={@note} />
        <.note_actions
          note={@note}
          current_scope={@current_scope}
          liked_uris={@liked_uris}
          blocked_uris={@blocked_uris}
          like_counts={@like_counts}
          reply_counts={@reply_counts}
          can_reply={!Entry.draft?(@root)}
        />
      </div>
    </li>
    """
  end

  # A row names its parent when that parent is another note, unless it is the
  # row above or the note in focus.
  defp replying_to_shown?(%{follows_parent?: true}, _focus_uri), do: false
  defp replying_to_shown?(%{note: %{in_reply_to_uri: uri}}, uri), do: false
  defp replying_to_shown?(%{note: %{in_reply_to: %Entry{type: :note}}}, _focus_uri), do: true
  defp replying_to_shown?(_row, _focus_uri), do: false

  attr :note, :map, required: true
  attr :root, :map, required: true
  attr :large, :boolean, default: false

  def note_header(assigns) do
    ~H"""
    <div class={[
      "flex flex-wrap items-baseline gap-x-2",
      if(@large, do: "text-base", else: "text-sm")
    ]}>
      <span class="font-semibold">{author_name(@note.author, @note.author_uri)}</span>
      <span
        :if={@note.author_uri == @root.author_uri}
        class="inline-flex items-center gap-0.5 rounded px-1.5 text-xs bg-base-200 text-base-content/80"
        data-author-badge
      >
        <.icon name="hero-pencil" class="w-3 h-3" /> {gettext("Author")}
      </span>
      <span :if={handle = author_handle(@note.author, @note.author_uri)} class="text-base-content/60">
        {handle}
      </span>
      <a
        href={~p"/notes/#{@note.id}"}
        class="text-base-content/60 hover:underline"
        data-note-link
      >
        <time datetime={@note.published_at_utc && DateTime.to_iso8601(@note.published_at_utc)}>
          {note_time(@note)}
        </time>
      </a>
    </div>
    """
  end

  defp note_time(%{published_at_local: nil}), do: ""

  defp note_time(note) do
    "#{Calendar.strftime(note.published_at_local, "%Y-%m-%d")} " <>
      format_local_datetime(note.published_at_local, note.published_tz, note.published_at_utc)
  end

  attr :note, :map, required: true
  attr :large, :boolean, default: false

  def note_body(assigns) do
    assigns = assign(assigns, :gallery, InlineImages.gallery_images(assigns.note))

    ~H"""
    <div class={[
      "note-content font-serif mt-1",
      if(@large, do: "text-lg leading-relaxed", else: "text-base leading-snug")
    ]}>
      {raw(EntryPhotoComponents.content_with_photos(@note))}
    </div>
    <div :if={@gallery != []} class="flex flex-wrap gap-2 mt-2">
      <figure :for={entry_image <- @gallery} class="m-0 w-48 max-w-full">
        <a href={Revix.Uploaders.Image.url({entry_image.image.file, entry_image.image}, :large)}>
          <img
            src={Revix.Uploaders.Image.url({entry_image.image.file, entry_image.image}, :medium)}
            alt={entry_image.image.alt || ""}
            class="rounded w-48 max-h-48 object-cover"
            loading="lazy"
            {dimension_attrs(entry_image.image, :medium)}
            {srcset_attrs(entry_image.image, "192px")}
          />
        </a>
        <figcaption
          :if={entry_image.image.caption_html}
          class="text-xs text-base-content/70 font-serif [overflow-wrap:anywhere]"
        >
          {raw(entry_image.image.caption_html)}
        </figcaption>
      </figure>
    </div>
    """
  end

  attr :note, :map, required: true
  attr :current_scope, :any, required: true
  attr :liked_uris, :any, required: true
  attr :blocked_uris, :any, default: MapSet.new()
  attr :like_counts, :map, required: true
  attr :reply_counts, :map, required: true
  attr :can_reply, :boolean, required: true
  attr :show_original, :boolean, default: false

  def note_actions(assigns) do
    assigns =
      assign(assigns,
        liked?: MapSet.member?(assigns.liked_uris, assigns.note.uri),
        likes: Map.get(assigns.like_counts, assigns.note.uri, 0),
        replies: Map.get(assigns.reply_counts, assigns.note.uri, 0),
        own?: own?(assigns.note, assigns.current_scope),
        name: author_name(assigns.note.author, assigns.note.author_uri),
        time: note_time(assigns.note),
        row_action: @row_action
      )

    ~H"""
    <div class="flex items-center gap-1 max-sm:gap-2 mt-1 -ml-2 text-sm text-base-content/70">
      <button
        :if={@can_reply}
        id={"reply-to-#{@note.id}"}
        type="button"
        class={@row_action}
        phx-click="open_composer"
        phx-value-parent_uri={@note.uri}
        phx-value-trigger={"reply-to-#{@note.id}"}
        aria-label={with_count(gettext("Reply to %{name}", name: @name), @replies, :replies)}
      >
        <.icon name="hero-chat-bubble-left" class="w-4 h-4" />
        <span :if={@replies > 0}>{@replies}</span>
      </button>
      <button
        id={"like-#{@note.id}"}
        type="button"
        class={@row_action}
        phx-click={if @liked?, do: "unlike_note", else: "like_note"}
        phx-value-uri={@note.uri}
        disabled={@own?}
        aria-label={with_count(like_label(@liked?, @name), @likes, :likes)}
        aria-pressed={to_string(@liked?)}
      >
        <.icon
          name={if @liked?, do: "hero-heart-solid", else: "hero-heart"}
          class={["w-4 h-4", @liked? && "text-error"]}
        />
        <span :if={@likes > 0} data-like-count>{@likes}</span>
      </button>
      <%= if @own? do %>
        <button
          id={"edit-note-#{@note.id}"}
          type="button"
          class={@row_action}
          phx-click="edit_note"
          phx-value-note_id={@note.id}
          phx-value-trigger={"edit-note-#{@note.id}"}
          aria-label={gettext("Edit your reply from %{time}", time: @time)}
        >
          <.icon name="hero-pencil-square" class="w-4 h-4" />
        </button>
        <button
          id={"delete-note-#{@note.id}"}
          type="button"
          class={[@row_action, "text-error"]}
          phx-click="delete_note"
          phx-value-note_id={@note.id}
          aria-label={gettext("Delete your reply from %{time}", time: @time)}
          data-confirm={gettext("Delete this reply?")}
        >
          <.icon name="hero-trash" class="w-4 h-4" />
        </button>
      <% end %>
      <span
        :if={MapSet.member?(@blocked_uris, @note.author_uri)}
        id={"blocked-author-#{@note.id}"}
        class="badge badge-ghost badge-sm"
      >
        {gettext("Blocked")}
      </span>
      <button
        :if={@note.origin == :remote and Scope.owner?(@current_scope)}
        id={"block-author-#{@note.id}"}
        type="button"
        class={@row_action}
        phx-click="open"
        phx-target="#block-dialog"
        phx-value-uri={@note.author_uri}
        aria-label={gettext("Block %{name}…", name: @name)}
        title={gettext("Block…")}
      >
        <.icon name="hero-no-symbol" class="w-4 h-4" />
      </button>
      <a
        :if={@show_original and @note.origin == :remote and is_binary(@note.url)}
        href={localized_url(@note.url)}
        class={@row_action}
        rel="nofollow noopener"
        data-original-link
      >
        <.icon name="hero-arrow-top-right-on-square" class="w-4 h-4" /> {gettext("Original")}
      </a>
    </div>
    """
  end

  attr :composer, :map, required: true
  attr :root, :map, required: true
  attr :content, :string, required: true
  attr :error, :string, default: nil
  attr :max_length, :integer, default: nil
  attr :removed_image_ids, :any, required: true
  attr :photos_dropped, :boolean, default: false
  attr :uploads, :any, default: nil

  def reply_dialog(assigns) do
    ~H"""
    <.sheet_dialog
      id="composer"
      title={composer_title(@composer.mode)}
      on_close="close_composer"
      return_focus={@composer.return_focus}
    >
      <.composer_parent :if={@composer.mode == :reply} parent={@composer.parent} root={@root} />
      <form
        id="composer-form"
        class="p-4"
        phx-change="validate"
        phx-submit="save"
        phx-auto-recover="recover_composer"
      >
        <input type="hidden" name="composer_mode" value={@composer.mode} />
        <input type="hidden" name="composer_target" value={composer_target(@composer)} />
        <input type="hidden" name="composer_trigger" value={@composer.return_focus} />
        <input
          type="hidden"
          name="composer_photos_dropped"
          value={to_string(@photos_dropped or pending_uploads?(@uploads))}
        />
        <input
          :for={id <- @removed_image_ids}
          type="hidden"
          name="composer_removed[]"
          value={id}
        />
        <textarea
          id="composer-content"
          name="content"
          aria-label={composer_title(@composer.mode)}
          class="textarea textarea-bordered w-full font-serif"
          placeholder={gettext("Write a reply…")}
          rows="4"
          data-dialog-initial-focus
          {limit_attrs(@max_length)}
        >{@content}</textarea>
        <p
          :if={@photos_dropped}
          id="composer-photos-dropped"
          class="text-sm text-base-content/70 mt-1"
        >
          {gettext("Photos you added before closing weren't kept.")}
        </p>
        <.composer_images
          :if={@composer.mode == :edit}
          note={@composer.note}
          removed_image_ids={@removed_image_ids}
        />
        <div :if={@uploads} class="mt-2">
          <.live_file_input
            :if={@composer.mode == :reply or edit_slots_left?(@composer.note, @removed_image_ids)}
            upload={@uploads.images}
            aria-label={gettext("Add photos")}
            class="file-input file-input-bordered file-input-sm w-full"
          />
          <div
            :for={entry <- @uploads.images.entries}
            id={"upload-entry-#{entry.ref}"}
            class="flex items-center gap-2 mt-1"
          >
            <.live_img_preview entry={entry} class="w-10 h-10 rounded object-cover" />
            <span class="text-sm truncate grow">{entry.client_name}</span>
            <progress value={entry.progress} max="100" class="progress progress-primary w-24" />
            <button
              type="button"
              phx-click="cancel_upload"
              phx-value-ref={entry.ref}
              class="btn btn-ghost btn-xs text-error"
              aria-label={gettext("Cancel upload of %{name}", name: entry.client_name)}
            >
              &times;
            </button>
          </div>
          <%= for entry <- @uploads.images.entries, err <- upload_errors(@uploads.images, entry) do %>
            <p class="text-error text-xs">{entry.client_name}: {upload_error_to_string(err)}</p>
          <% end %>
          <p :for={err <- upload_errors(@uploads.images)} class="text-error text-xs mt-1">
            {upload_error_to_string(err)}
          </p>
        </div>
        <p :if={@error} id="composer-error" role="alert" class="text-error text-sm mt-2">
          {@error}
        </p>
        <div class="flex items-center justify-end gap-3 mt-3">
          <span
            :if={left = remaining(@max_length, @content)}
            id="composer-remaining"
            class={["text-sm", if(left < 0, do: "text-error", else: "text-base-content/60")]}
          >
            {left}<span class="sr-only">{gettext("characters left")}</span>
          </span>
          <button
            id="composer-submit"
            type="submit"
            class="btn btn-primary btn-sm"
            disabled={not submittable?(@composer, @content, @uploads)}
            phx-disable-with={
              if @composer.mode == :edit, do: gettext("Saving…"), else: gettext("Posting…")
            }
          >
            {submit_label(@composer, @uploads)}
          </button>
        </div>
      </form>
    </.sheet_dialog>
    """
  end

  attr :parent, :map, required: true
  attr :root, :map, required: true

  defp composer_parent(%{parent: %{type: :note}} = assigns) do
    ~H"""
    <figure id="composer-parent" class="px-4 pt-3 m-0">
      <figcaption class="flex items-center gap-2 text-sm">
        <.note_avatar author={@parent.author} author_uri={@parent.author_uri} width={6} />
        <span class="font-semibold">{author_name(@parent.author, @parent.author_uri)}</span>
      </figcaption>
      <blockquote class="font-serif text-sm text-base-content/70 mt-1 ml-8 pl-3 border-l-2 border-base-300 line-clamp-3">
        {raw(InlineImages.resolve(@parent.content_html, [], & &1))}
      </blockquote>
    </figure>
    """
  end

  defp composer_parent(assigns) do
    ~H"""
    <figure id="composer-parent" class="px-4 pt-3 m-0">
      <figcaption class="flex items-center gap-2 text-sm">
        <.note_avatar author={@parent.author} author_uri={@parent.author_uri} width={6} />
        <span>
          <span class="font-semibold">{author_name(@parent.author, @parent.author_uri)}</span>
          <.root_summary root={@parent} />
        </span>
      </figcaption>
    </figure>
    """
  end

  attr :note, :map, required: true
  attr :removed_image_ids, :any, required: true

  defp composer_images(assigns) do
    ~H"""
    <ul
      :if={@note.entry_images != []}
      class="flex flex-wrap gap-2 mt-2"
      aria-label={gettext("Photos on this reply")}
    >
      <li
        :for={{entry_image, index} <- Enum.with_index(@note.entry_images, 1)}
        id={"edit-image-#{entry_image.image.id}"}
        class="flex flex-col items-center gap-1"
        data-removed={to_string(MapSet.member?(@removed_image_ids, entry_image.image.id))}
      >
        <img
          src={Revix.Uploaders.Image.url({entry_image.image.file, entry_image.image}, :medium)}
          alt={entry_image.image.alt || ""}
          class={[
            "w-20 h-20 rounded object-cover",
            MapSet.member?(@removed_image_ids, entry_image.image.id) && "opacity-30"
          ]}
        />
        <button
          type="button"
          class="btn btn-soft btn-xs"
          phx-click="toggle_image_removal"
          phx-value-image-id={entry_image.image.id}
          aria-label={
            if MapSet.member?(@removed_image_ids, entry_image.image.id),
              do: gettext("Keep photo %{index}", index: index),
              else: gettext("Remove photo %{index}", index: index)
          }
        >
          {if MapSet.member?(@removed_image_ids, entry_image.image.id),
            do: gettext("Undo"),
            else: gettext("Remove")}
        </button>
      </li>
    </ul>
    """
  end

  def composer_target(%{mode: :reply, parent: %{uri: uri}}), do: uri
  def composer_target(%{mode: :edit, note: %{id: id}}), do: id
end
