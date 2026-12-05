defmodule RevixWeb.CommentSectionLive do
  use RevixWeb, :live_view

  import RevixWeb.Live.EntryHelpers

  alias Revix.Entries
  alias Revix.Likes
  alias Revix.People.Scope
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Live.BrowserTimezone

  @max_images 4
  @image_upload_opts [
    accept: ~w(.jpg .jpeg .gif .png .webp),
    max_entries: @max_images,
    max_file_size: 20_000_000,
    auto_upload: true
  ]

  @impl true
  def mount(_params, session, socket) do
    session["checkin_uri"]
    |> Entries.get_entry_by_uri()
    |> mount_for_entry(session, socket)
  end

  # The entry can be deleted between the page render and the socket connecting;
  # render nothing rather than crash.
  defp mount_for_entry({:error, :not_found}, _session, socket) do
    {:ok, assign(socket, :checkin, nil)}
  end

  defp mount_for_entry({:ok, checkin}, session, socket) do
    scope = RevixWeb.Live.PersonAuth.scope_from_session(session)

    if connected?(socket) do
      Entries.subscribe_to_context(checkin.context)
    end

    comment_tree = Entries.Comments.get_comment_tree(checkin)

    can_upload = Scope.contributor?(scope)

    socket =
      socket
      |> assign(:checkin, checkin)
      |> assign(:sign_in_path, sign_in_path(session["return_to"]))
      |> assign(:current_scope, scope)
      |> assign(:comment_max_length, Entries.Comments.comment_max_length(scope))
      |> assign(:comment_tree, comment_tree)
      |> assign_like_state(comment_tree)
      |> assign(:timezone, BrowserTimezone.from_connect_params(socket))
      |> assign(:reply_to_id, nil)
      |> assign(comment_error: nil, reply_error: nil, edit_error: nil)
      |> assign(:reply_content, "")
      |> assign(:editing_id, nil)
      |> assign(:edit_removed_image_ids, MapSet.new())
      |> assign(:edit_content, nil)
      |> assign(:new_comment_content, "")
      |> assign(:can_upload_images, !!can_upload)

    socket =
      if can_upload do
        socket
        |> allow_upload(:images, @image_upload_opts)
        |> allow_upload(:edit_images, @image_upload_opts)
        |> assign(:upload_captions, %{})
        |> assign(:upload_order, [])
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply, assign(socket, :new_comment_content, Map.get(params, "content", ""))}
  end

  @impl true
  def handle_event("validate_reply", params, socket) do
    {:noreply, assign(socket, :reply_content, Map.get(params, "content", ""))}
  end

  @impl true
  def handle_event("cancel_comment", _params, socket) do
    {:noreply,
     socket
     |> assign(:new_comment_content, "")
     |> maybe_reset_comment_uploads()}
  end

  # The form and buttons for these are only rendered for a signed-in viewer,
  # but a client can send the events anyway.
  @impl true
  def handle_event(event, _params, %{assigns: %{current_scope: nil}} = socket)
      when event in ~w(submit_comment submit_reply like_comment unlike_comment) do
    {:noreply, put_flash(socket, :error, "You must sign in to do that.")}
  end

  @impl true
  def handle_event("submit_comment", %{"content" => content}, socket) do
    scope = socket.assigns.current_scope
    checkin = socket.assigns.checkin
    tz = socket.assigns.timezone
    has_media? = socket.assigns.can_upload_images and socket.assigns.uploads.images.entries != []

    case Entries.Comments.create_comment(
           scope,
           checkin,
           %{"content" => content, "published_tz" => tz},
           &CanonicalRoutes.note_uri/1,
           &CanonicalRoutes.note_url/1,
           allow_empty_content: has_media?,
           announce: false
         ) do
      {:ok, comment} ->
        socket =
          if socket.assigns.can_upload_images do
            consume_uploads(socket, comment.id, scope.person.uri)

            socket
            |> assign(:upload_order, [])
            |> assign(:upload_captions, %{})
          else
            socket
          end

        Entries.Comments.announce_comment_created(comment)

        {:noreply,
         socket
         |> assign(new_comment_content: "", comment_error: nil)
         |> focus_element("comment-content")}

      {:error, changeset} ->
        {:noreply,
         assign(socket, :comment_error, save_error("Couldn't post your comment.", changeset))}
    end
  end

  @impl true
  def handle_event("submit_reply", %{"comment_id" => parent_id, "content" => content}, socket) do
    scope = socket.assigns.current_scope
    tz = socket.assigns.timezone

    with {:ok, parent} <- Entries.Comments.get_comment(parent_id),
         :ok <- in_thread(parent, socket.assigns.checkin) do
      case Entries.Comments.create_reply(
             scope,
             parent,
             %{"content" => content, "published_tz" => tz},
             &CanonicalRoutes.note_uri/1,
             &CanonicalRoutes.note_url/1,
             context: socket.assigns.checkin.context
           ) do
        {:ok, _reply} ->
          {:noreply,
           socket
           |> assign(reply_to_id: nil, reply_content: "", reply_error: nil)
           |> focus_element("reply-to-#{parent.id}")}

        {:error, changeset} ->
          {:noreply,
           assign(socket, :reply_error, save_error("Couldn't post your reply.", changeset))}
      end
    else
      _ ->
        {:noreply,
         assign(socket, :reply_error, "That comment is no longer available to reply to.")}
    end
  end

  @impl true
  def handle_event("like_comment", %{"comment_uri" => comment_uri}, socket) do
    scope = socket.assigns.current_scope
    tz = socket.assigns.timezone
    context_uri = socket.assigns.checkin.context

    case Likes.like_entry(scope, comment_uri, tz, context_uri) do
      {:ok, _} ->
        {:noreply, socket}

      {:error, :self_like} ->
        {:noreply, socket}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not like comment.")}
    end
  end

  @impl true
  def handle_event("unlike_comment", %{"comment_uri" => comment_uri}, socket) do
    scope = socket.assigns.current_scope
    context_uri = socket.assigns.checkin.context

    case Likes.unlike_entry(scope, comment_uri, context_uri) do
      {:ok, _} -> {:noreply, socket}
      {:error, _} -> {:noreply, socket}
    end
  end

  @impl true
  def handle_event("reply_to", %{"comment_id" => id}, socket) do
    {:noreply, assign(socket, reply_to_id: id, reply_content: "", reply_error: nil)}
  end

  @impl true
  def handle_event("cancel_reply", _params, socket) do
    {:noreply, assign(socket, reply_to_id: nil, reply_content: "", reply_error: nil)}
  end

  @impl true
  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, handle_cancel_upload(socket, ref)}
  end

  @impl true
  def handle_event("edit_comment", %{"comment_id" => id}, socket) do
    {:noreply, socket |> reset_edit() |> assign(:editing_id, id)}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, reset_edit(socket)}
  end

  # Keeps the typed text so re-renders (an upload finishing, a photo being
  # marked for removal) don't put the saved text back in the textarea.
  @impl true
  def handle_event("validate_edit", params, socket) do
    {:noreply, assign(socket, :edit_content, Map.get(params, "content"))}
  end

  @impl true
  def handle_event("toggle_edit_image_removal", %{"image-id" => image_id}, socket) do
    {:noreply, update(socket, :edit_removed_image_ids, &toggle_member(&1, image_id))}
  end

  @impl true
  def handle_event("cancel_edit_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :edit_images, ref)}
  end

  @impl true
  def handle_event("update_comment", %{"comment_id" => id, "content" => content}, socket) do
    scope = socket.assigns.current_scope

    with {:ok, comment} <- Entries.Comments.get_comment_with_author(id),
         :ok <- authorize_edit(comment, scope),
         :ok <- not_tombstoned(comment),
         {:ok, plan} <- edit_image_plan(socket, comment),
         {:ok, updated} <- save_edit(scope, comment, content, plan) do
      Enum.each(plan.removed_ids, &Revix.Media.remove_image_from_entry(comment.id, &1))
      consume_edit_uploads(socket, comment)
      Entries.Comments.announce_comment_updated(updated)
      {:noreply, socket |> reset_edit_assigns() |> focus_element("edit-comment-#{comment.id}")}
    else
      error -> {:noreply, assign(socket, :edit_error, edit_error_message(error))}
    end
  end

  @impl true
  def handle_event("delete_comment", %{"comment_id" => id}, socket) do
    with {:ok, comment} <- Entries.Comments.get_comment(id),
         :ok <- authorize_edit(comment, socket.assigns.current_scope) do
      Entries.tombstone_entry(comment)
      {:noreply, socket}
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Not authorized.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Comment not found.")}
    end
  end

  @impl true
  def handle_info({:comment_created, _comment}, socket) do
    {:noreply, reload_comments(socket)}
  end

  @impl true
  def handle_info({:comment_updated, _comment}, socket) do
    {:noreply, reload_comments(socket)}
  end

  @impl true
  def handle_info({:comment_tombstoned, _comment_id}, socket) do
    {:noreply, reload_comments(socket)}
  end

  @impl true
  def handle_info({:comment_deleted, _comment_id}, socket) do
    {:noreply, reload_comments(socket)}
  end

  @impl true
  def handle_info({:entry_liked, _object_uri, _liker_uri}, socket) do
    {:noreply, reload_like_counts(socket)}
  end

  @impl true
  def handle_info({:entry_unliked, _object_uri, _liker_uri}, socket) do
    {:noreply, reload_like_counts(socket)}
  end

  defp reload_comments(socket) do
    comment_tree = Entries.Comments.get_comment_tree(socket.assigns.checkin)

    socket
    |> assign(:comment_tree, comment_tree)
    |> assign_like_state(comment_tree)
  end

  defp reload_like_counts(socket) do
    assign_like_state(socket, Entries.Comments.get_comment_tree(socket.assigns.checkin))
  end

  defp assign_like_state(socket, comment_tree) do
    like_state = load_like_state(socket.assigns.current_scope, comment_tree)

    socket
    |> assign(:liked_uris, like_state.liked_uris)
    |> assign(:like_counts, like_state.like_counts)
    |> assign(:liker_map, like_state.liker_map)
  end

  defp load_like_state(nil, _comment_tree) do
    %{liked_uris: MapSet.new(), like_counts: %{}, liker_map: %{}}
  end

  defp load_like_state(scope, comment_tree) do
    all_uris = all_comment_uris(comment_tree)
    like_counts = Likes.count_active_likes_by_object_uris(all_uris)
    liker_map = Likes.get_active_likes_by_object_uris(all_uris)

    liked_uris =
      all_uris
      |> Enum.filter(&Likes.liked_by?(scope.person.uri, &1))
      |> MapSet.new()

    %{liked_uris: liked_uris, like_counts: like_counts, liker_map: liker_map}
  end

  defp all_comment_uris(comment_tree) do
    Enum.map(comment_tree, & &1.uri)
  end

  # Leaving the editor without saving also drops its pending uploads. After a
  # save they have been consumed, so only the assigns are reset.
  defp reset_edit(socket), do: socket |> reset_edit_assigns() |> cancel_edit_uploads()

  defp reset_edit_assigns(socket),
    do:
      assign(socket,
        editing_id: nil,
        edit_error: nil,
        edit_content: nil,
        edit_removed_image_ids: MapSet.new()
      )

  defp cancel_edit_uploads(%{assigns: %{can_upload_images: true}} = socket) do
    Enum.reduce(socket.assigns.uploads.edit_images.entries, socket, fn entry, acc ->
      cancel_upload(acc, :edit_images, entry.ref)
    end)
  end

  defp cancel_edit_uploads(socket), do: socket

  # The file input shows while the images the edit keeps leave room for more.
  # Pending uploads don't hide it; saving refuses an edit over the limit.
  defp edit_slots_left?(comment, removed_ids) do
    kept = Enum.reject(comment.entry_images, &MapSet.member?(removed_ids, &1.image_id))
    length(kept) < @max_images
  end

  defp toggle_member(set, value) do
    if MapSet.member?(set, value), do: MapSet.delete(set, value), else: MapSet.put(set, value)
  end

  # Works out which of the comment's own images the edit removes, and refuses
  # an edit that would leave the comment with more images than it may have.
  defp edit_image_plan(socket, comment) do
    removed_ids =
      comment.entry_images
      |> Enum.map(& &1.image_id)
      |> Enum.filter(&MapSet.member?(socket.assigns.edit_removed_image_ids, &1))

    total =
      length(comment.entry_images) - length(removed_ids) + length(edit_uploads(socket))

    within_image_limit(%{removed_ids: removed_ids, total: total})
  end

  defp within_image_limit(%{total: total}) when total > @max_images,
    do: {:error, :too_many_images}

  defp within_image_limit(plan), do: {:ok, plan}

  # Saves the text without announcing it, so the image changes land before
  # the broadcast and the federated Update.
  defp save_edit(scope, comment, content, %{total: total}) do
    Entries.Comments.update_comment(scope, comment, %{"content" => content},
      allow_empty_content: total > 0,
      announce: false
    )
  end

  defp edit_uploads(%{assigns: %{can_upload_images: true}} = socket),
    do: Enum.filter(socket.assigns.uploads.edit_images.entries, & &1.done?)

  defp edit_uploads(_socket), do: []

  defp consume_edit_uploads(%{assigns: %{can_upload_images: true}} = socket, comment) do
    consume_uploads(
      socket,
      comment.id,
      socket.assigns.current_scope.person.uri,
      length(comment.entry_images),
      upload: :edit_images,
      order: [],
      captions: %{}
    )
  end

  defp consume_edit_uploads(_socket, _comment), do: []

  defp edit_error_message({:error, %Ecto.Changeset{} = changeset}),
    do: save_error("Couldn't save your edit.", changeset)

  defp edit_error_message({:error, :unauthorized}), do: "You can only edit your own comments."
  defp edit_error_message({:error, :tombstoned}), do: "This comment has been deleted."

  defp edit_error_message({:error, :too_many_images}),
    do: "A comment can have at most #{@max_images} photos."

  defp edit_error_message(_error), do: "That comment is no longer available."

  defp authorize_edit(comment, scope) do
    if scope && comment.author_uri == scope.person.uri, do: :ok, else: {:error, :unauthorized}
  end

  # This LiveView is rendered inside a controller page, whose flash it can't
  # reach, so form errors are shown inline and say what went wrong.
  defp save_error(lead, %Ecto.Changeset{} = changeset) do
    details =
      changeset
      |> Ecto.Changeset.traverse_errors(&RevixWeb.CoreComponents.translate_error/1)
      |> Enum.flat_map(fn {field, messages} ->
        Enum.map(messages, &"#{Phoenix.Naming.humanize(field)} #{&1}.")
      end)

    Enum.join([lead | details], " ")
  end

  defp sign_in_path(nil), do: ~p"/people/signin"
  defp sign_in_path(return_to), do: ~p"/people/signin?#{[return_to: return_to]}"

  # The same three links get_comment_tree/1 uses to show a comment in this thread.
  defp in_thread(%{context: context}, %{context: context}), do: :ok
  defp in_thread(%{context: uri}, %{uri: uri}), do: :ok
  defp in_thread(%{in_reply_to_uri: uri}, %{uri: uri}), do: :ok
  defp in_thread(_comment, _checkin), do: {:error, :not_found}

  defp not_tombstoned(%{tombstoned_at: nil}), do: :ok
  defp not_tombstoned(%{}), do: {:error, :tombstoned}

  defp unique_comment_authors(comment_tree) do
    comment_tree
    |> Enum.map(& &1.author)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
  end

  attr :author, :map, default: nil
  attr :author_uri, :string, default: nil
  attr :width, :integer, default: 8

  defp comment_avatar(%{author: nil} = assigns) do
    ~H"""
    <div class="avatar avatar-placeholder" title={remote_author_label(@author_uri)}>
      <div class={"w-#{@width} rounded-full bg-neutral text-neutral-content flex items-center justify-center"}>
        <.icon name="hero-user" class="w-1/2 h-1/2" />
      </div>
    </div>
    """
  end

  defp comment_avatar(assigns) do
    ~H"""
    <.activity_avatar author={@author} width={@width} />
    """
  end

  attr :comment, :map, required: true
  attr :current_scope, :map, default: nil
  attr :liked_uris, :any, required: true
  attr :like_counts, :map, required: true
  attr :liker_map, :map, required: true
  attr :editing_id, :string, default: nil
  attr :edit_error, :string, default: nil
  attr :comment_max_length, :integer, default: nil
  attr :edit_removed_image_ids, :any, default: MapSet.new()
  attr :edit_content, :string, default: nil, doc: "text typed in the editor, nil until changed"
  attr :edit_upload, :any, default: nil, doc: "the :edit_images upload, nil when uploads are off"

  defp comment_row(%{comment: %{tombstoned_at: ts}} = assigns) when not is_nil(ts) do
    ~H"""
    <div class="chat-header mb-1">
      <time class="text-xs opacity-50">
        {Calendar.strftime(@comment.published_at_local, "%Y-%m-%d")} {format_local_datetime(
          @comment.published_at_local,
          @comment.published_tz,
          @comment.published_at_utc
        )}
      </time>
    </div>
    <div class="chat-bubble italic opacity-50">[deleted]</div>
    """
  end

  defp comment_row(assigns) do
    ~H"""
    <div class="chat-header mb-1 flex items-center gap-1">
      <time class="text-xs opacity-50">
        {Calendar.strftime(@comment.published_at_local, "%Y-%m-%d")} {format_local_datetime(
          @comment.published_at_local,
          @comment.published_tz,
          @comment.published_at_utc
        )}
      </time>
      <%= if @comment.in_reply_to && @comment.in_reply_to.type == :note do %>
        <a
          href={"#comment-#{@comment.in_reply_to.id}"}
          class="flex items-center gap-1 text-xs opacity-50"
        >
          in reply to
          <.comment_avatar
            author={@comment.in_reply_to.author}
            author_uri={@comment.in_reply_to.author_uri}
            width={5}
          />
        </a>
      <% end %>
    </div>

    <%= if @editing_id == @comment.id do %>
      <form
        id={"edit-form-#{@comment.id}"}
        phx-change="validate_edit"
        phx-submit="update_comment"
        class="mt-1"
      >
        <input type="hidden" name="comment_id" value={@comment.id} />
        <textarea
          name="content"
          aria-label="Edit comment"
          class="textarea textarea-bordered w-full text-sm"
          rows="3"
          phx-mounted={JS.focus()}
          phx-keydown={JS.push("cancel_edit") |> JS.pop_focus()}
          phx-key="Escape"
          {if @comment_max_length, do: [maxlength: @comment_max_length], else: []}
        >{@edit_content || @comment.content}</textarea>
        <ul
          :if={@comment.entry_images != []}
          class="flex flex-wrap gap-2 mt-2"
          aria-label="Photos on this comment"
        >
          <li
            :for={{entry_image, index} <- Enum.with_index(@comment.entry_images, 1)}
            id={"edit-image-#{entry_image.image.id}"}
            class="flex flex-col items-center gap-1"
            data-removed={to_string(MapSet.member?(@edit_removed_image_ids, entry_image.image.id))}
          >
            <img
              src={Revix.Uploaders.Image.url({entry_image.image.file, entry_image.image}, :medium)}
              alt={entry_image.image.alt || ""}
              class={[
                "w-20 h-20 rounded object-cover",
                MapSet.member?(@edit_removed_image_ids, entry_image.image.id) && "opacity-30"
              ]}
            />
            <button
              type="button"
              class="btn btn-soft btn-xs"
              phx-click="toggle_edit_image_removal"
              phx-value-image-id={entry_image.image.id}
              aria-label={
                if MapSet.member?(@edit_removed_image_ids, entry_image.image.id),
                  do: "Keep photo #{index}",
                  else: "Remove photo #{index}"
              }
            >
              {if MapSet.member?(@edit_removed_image_ids, entry_image.image.id),
                do: "Undo",
                else: "Remove"}
            </button>
          </li>
        </ul>
        <div :if={@edit_upload} class="mt-2">
          <.live_file_input
            :if={edit_slots_left?(@comment, @edit_removed_image_ids)}
            upload={@edit_upload}
            aria-label="Add photos"
            class="file-input file-input-bordered file-input-sm w-full"
          />
          <%= for entry <- @edit_upload.entries do %>
            <div id={"edit-upload-entry-#{entry.ref}"} class="flex items-center gap-2 mt-1">
              <.live_img_preview entry={entry} class="w-10 h-10 rounded object-cover" />
              <span class="text-sm truncate grow">{entry.client_name}</span>
              <progress value={entry.progress} max="100" class="progress progress-primary w-24" />
              <button
                type="button"
                phx-click="cancel_edit_upload"
                phx-value-ref={entry.ref}
                class="btn btn-ghost btn-xs text-error"
                aria-label={"Cancel upload of #{entry.client_name}"}
              >
                &times;
              </button>
            </div>
            <p :for={err <- upload_errors(@edit_upload, entry)} class="text-error text-xs">
              {entry.client_name}: {upload_error_to_string(err)}
            </p>
          <% end %>
          <p :for={err <- upload_errors(@edit_upload)} class="text-error text-xs mt-1">
            {upload_error_to_string(err)}
          </p>
        </div>
        <p :if={@edit_error} role="alert" class="text-error text-sm mt-1">{@edit_error}</p>
        <div class="flex gap-1 mt-1">
          <button type="submit" class="btn btn-primary btn-sm">Save</button>
          <button
            id={"cancel-edit-#{@comment.id}"}
            type="button"
            class="btn btn-soft btn-sm"
            phx-click={JS.push("cancel_edit") |> JS.pop_focus()}
          >
            Cancel
          </button>
        </div>
      </form>
    <% else %>
      <div class={[
        "chat-bubble",
        if(@current_scope && @current_scope.person.uri == @comment.author_uri,
          do: "chat-bubble-accent"
        )
      ]}>
        <div class="font-serif text-sm">
          {raw(@comment.content_html)}
        </div>
        <%= if @comment.entry_images != [] do %>
          <div class="flex flex-wrap gap-2 mt-2">
            <%= for entry_image <- @comment.entry_images do %>
              <figure class="m-0">
                <a href={
                  Revix.Uploaders.Image.url({entry_image.image.file, entry_image.image}, :large)
                }>
                  <img
                    src={
                      Revix.Uploaders.Image.url(
                        {entry_image.image.file, entry_image.image},
                        :medium
                      )
                    }
                    alt={entry_image.image.alt || ""}
                    class="rounded w-48 max-h-48 object-cover"
                    loading="lazy"
                    {dimension_attrs(entry_image.image, :medium)}
                    {srcset_attrs(entry_image.image, "192px")}
                  />
                </a>
                <%= if entry_image.image.caption_html do %>
                  <figcaption class="text-xs text-base-content/70 font-serif">
                    {raw(entry_image.image.caption_html)}
                  </figcaption>
                <% end %>
              </figure>
            <% end %>
          </div>
        <% end %>
      </div>
      <div class="chat-footer opacity-80 flex items-center mt-1">
        <%= if @current_scope do %>
          <button
            class="btn btn-soft btn-sm"
            phx-click={
              if MapSet.member?(@liked_uris, @comment.uri), do: "unlike_comment", else: "like_comment"
            }
            phx-value-comment_uri={@comment.uri}
            disabled={@current_scope.person.uri == @comment.author_uri}
          >
            {if MapSet.member?(@liked_uris, @comment.uri), do: "Unlike", else: "Like"}
            <.icon
              name={
                if MapSet.member?(@liked_uris, @comment.uri),
                  do: "hero-heart-solid",
                  else: "hero-heart"
              }
              class={[
                "w-4 h-4",
                if(MapSet.member?(@liked_uris, @comment.uri),
                  do: "text-error",
                  else: "text-current"
                )
              ]}
            />
          </button>
          <%= for like <- Enum.take(Map.get(@liker_map, @comment.uri, []), 3), like.author do %>
            <.activity_avatar author={like.author} width={5} />
          <% end %>
          <button
            id={"reply-to-#{@comment.id}"}
            class="btn btn-soft btn-sm"
            phx-click={JS.push_focus(to: "#reply-to-#{@comment.id}") |> JS.push("reply_to")}
            phx-value-comment_id={@comment.id}
          >
            Reply
          </button>
        <% end %>
        <%= if @current_scope && @current_scope.person.uri == @comment.author_uri do %>
          <button
            id={"edit-comment-#{@comment.id}"}
            class="btn btn-soft btn-sm"
            phx-click={JS.push_focus(to: "#edit-comment-#{@comment.id}") |> JS.push("edit_comment")}
            phx-value-comment_id={@comment.id}
            aria-label="Edit comment"
          >
            <.icon name="hero-pencil-square" class="w-4 h-4" />
          </button>
          <button
            class="btn btn-soft btn-sm text-error"
            phx-click="delete_comment"
            phx-value-comment_id={@comment.id}
            aria-label="Delete comment"
            data-confirm="Delete this comment?"
          >
            <.icon name="hero-trash" class="w-4 h-4" />
          </button>
        <% end %>
      </div>
    <% end %>
    """
  end

  attr :comment_id, :string, required: true
  attr :comment_max_length, :integer, default: nil
  attr :reply_content, :string, default: ""
  attr :reply_error, :string, default: nil

  defp reply_form(assigns) do
    ~H"""
    <form
      id={"reply-form-#{@comment_id}"}
      class="mt-2"
      phx-change="validate_reply"
      phx-submit="submit_reply"
    >
      <input type="hidden" name="comment_id" value={@comment_id} />
      <textarea
        name="content"
        aria-label="Reply"
        class="textarea textarea-bordered w-full text-sm"
        placeholder="Write a reply..."
        rows="2"
        phx-mounted={JS.focus()}
        {if @comment_max_length, do: [maxlength: @comment_max_length], else: []}
      >{@reply_content}</textarea>
      <p :if={@reply_error} role="alert" class="text-error text-sm mt-1">{@reply_error}</p>
      <div class="flex gap-1 mt-1">
        <button
          type="submit"
          class="btn btn-primary btn-sm"
          disabled={not content_submittable?(@reply_content)}
        >
          Reply
        </button>
        <button
          id={"cancel-reply-#{@comment_id}"}
          type="button"
          class="btn btn-soft btn-sm"
          phx-click={JS.push("cancel_reply") |> JS.pop_focus()}
        >
          Cancel
        </button>
      </div>
    </form>
    """
  end

  # The form that had focus is gone once it's saved; put focus somewhere useful.
  defp focus_element(socket, id), do: push_event(socket, "focus-element", %{id: id})

  defp remote_author_label(nil), do: "Unknown"

  defp remote_author_label(uri) do
    parsed = URI.parse(uri)
    username = parsed.path |> Path.basename()
    if parsed.host, do: "@#{username}@#{parsed.host}", else: uri
  end

  defp upload_error_to_string(:too_large), do: "File is too large (max 20MB)"
  defp upload_error_to_string(:too_many_files), do: "Too many files (max 4)"
  defp upload_error_to_string(:not_accepted), do: "File type not accepted"
  defp upload_error_to_string(err), do: "Upload error: #{inspect(err)}"

  # True when the textarea holds non-blank text. Drives the Reply button and is
  # the text half of `comment_submittable?/3`.
  defp content_submittable?(content), do: String.trim(content || "") != ""

  # The Comment button is enabled once the textarea has non-blank text or at least
  # one image is staged (an image-only comment is allowed).
  defp comment_submittable?(content, true, uploads) do
    content_submittable?(content) or uploads.images.entries != []
  end

  defp comment_submittable?(content, _can_upload_images, _uploads) do
    content_submittable?(content)
  end

  # Clears any images staged on the top-level comment form. No-op when the
  # current person cannot upload (the upload was never allow_upload'd).
  defp maybe_reset_comment_uploads(%{assigns: %{can_upload_images: true}} = socket) do
    Enum.reduce(socket.assigns.uploads.images.entries, socket, fn entry, acc ->
      handle_cancel_upload(acc, entry.ref)
    end)
  end

  defp maybe_reset_comment_uploads(socket), do: socket
end
