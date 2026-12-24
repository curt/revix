defmodule RevixWeb.ConversationLive do
  @moduledoc """
  The conversation under a checkin, a post, or a single note.

  Rendered inside a controller page with `live_render/3`. The session names the
  entry or note in focus (`"focus_uri"`). With a checkin or post in focus, the
  page shows the entry itself and this LiveView shows its replies as a flat
  list in depth-first order. With a note in focus, this LiveView shows the whole
  view: a line naming the entry the conversation hangs off, the replies leading
  to the note (folded when there are many), the note, and the replies under it.

  Signed-out visitors see only a reply count and the repliers' avatars, never
  any reply text. A note in focus shows nothing to them at all; the note page
  shows its own sign-in gate.

  Writing and editing happen in one dialog (`@composer`), opened as a modal by
  the `ReplyDialog` hook. After a reconnect, LiveView's form recovery reopens
  it with its text and photos marked for removal (`recover_composer`), unless
  that text was already saved. Photos being uploaded are dropped, and the
  dialog says so; drafts stashed for other replies (`ConversationLive.Drafts`)
  are lost. Rows and the dialog are drawn by `ConversationComponents`.
  """
  use RevixWeb, :live_view

  on_mount RevixWeb.Live.Locale

  import RevixWeb.ConversationComponents
  import RevixWeb.Live.EntryHelpers

  alias Revix.Blocks
  alias Revix.Entries
  alias Revix.Entries.Conversation
  alias Revix.Entries.Entry
  alias Revix.Entries.Fetched
  alias Revix.Likes
  alias Revix.People.Scope
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.ConversationLive.Drafts
  alias RevixWeb.Live.BrowserTimezone
  alias RevixWeb.Live.PersonAuth

  @max_images RevixWeb.ConversationComponents.max_images()
  @image_upload_opts [
    accept: ~w(.jpg .jpeg .gif .png .webp),
    max_entries: @max_images,
    max_file_size: 20_000_000,
    auto_upload: true
  ]

  @impl true
  def mount(_params, session, socket) do
    scope = PersonAuth.scope_from_session(session)

    socket =
      socket
      |> assign(:current_scope, scope)
      |> assign(:focus_uri, session["focus_uri"])
      |> assign(:sign_in_path, sign_in_path(session["return_to"]))
      |> assign(:timezone, BrowserTimezone.from_connect_params(socket))
      |> load_conversation()

    {:ok, socket |> maybe_subscribe() |> assign_composer_defaults() |> allow_images()}
  end

  # Loads (or reloads) everything the view shows from the focus URI. A focus
  # that has gone, a root the viewer may not see, or a note in focus for a
  # signed-out viewer leaves `@root` nil, and the view renders nothing.
  defp load_conversation(socket) do
    case resolve(socket.assigns.focus_uri, socket.assigns.current_scope) do
      {:ok, root, focus, ancestors} ->
        notes = Entries.Conversations.get_conversation(root)
        focus = find_note(notes, focus.uri) || focus
        ancestors = Enum.map(ancestors, &(find_note(notes, &1.uri) || &1))

        socket
        |> assign(root: root, focus: focus, ancestors: ancestors, notes: notes)
        |> assign(:rows, rows(root, focus, notes))
        |> assign(:reply_counts, Conversation.reply_counts(notes))
        |> assign_like_state([focus | ancestors] ++ notes)
        |> assign_fetched_notice()
        |> assign_blocked_uris()

      :none ->
        assign(socket,
          root: nil,
          focus: nil,
          ancestors: [],
          notes: [],
          rows: [],
          blocked_uris: MapSet.new()
        )
    end
  end

  defp resolve(focus_uri, scope) do
    with {:ok, entry} <- Entries.get_entry_by_uri(focus_uri),
         {:ok, root, focus, ancestors} <- chain(entry, scope),
         :ok <- Entries.authorize_view(root, scope),
         true <- Entries.can_view?(root, scope) do
      {:ok, root, focus, ancestors}
    else
      _ -> :none
    end
  end

  defp chain(%Entry{type: :note}, nil), do: {:error, :signed_out}

  defp chain(%Entry{type: :note} = note, _scope) do
    with {:ok, root, ancestors} <- Entries.Conversations.ancestor_chain(note) do
      {:ok, root, Entries.Conversations.preload_for_display(note), ancestors}
    end
  end

  # A remote checkin has no page of its own, so its /notes page shows it in
  # focus, the way a note is shown.
  defp chain(%Entry{type: :checkin, origin: :remote} = entry, _scope) do
    root = entry |> Revix.Repo.preload(:place) |> Entries.Conversations.preload_for_display()
    {:ok, root, root, []}
  end

  defp chain(%Entry{} = entry, _scope) do
    root = Revix.Repo.preload(entry, [:author, :place])
    {:ok, root, root, []}
  end

  defp rows(%{uri: uri} = root, %{uri: uri}, notes), do: Conversation.flatten(root.uri, notes)
  defp rows(_root, focus, notes), do: Conversation.subtree(focus.uri, notes)

  defp find_note(notes, uri), do: Enum.find(notes, &(&1.uri == uri))

  defp maybe_subscribe(%{assigns: %{root: %Entry{} = root}} = socket) do
    if connected?(socket),
      do: Entries.subscribe_to_context(Entries.Conversations.thread_uri(root))

    socket
  end

  defp maybe_subscribe(socket), do: socket

  defp assign_composer_defaults(socket) do
    assign(socket,
      composer: nil,
      composer_content: "",
      composer_error: nil,
      removed_image_ids: MapSet.new(),
      photos_dropped: false,
      drafts: %{},
      notice: nil,
      note_max_length: Entries.Notes.note_max_length(socket.assigns.current_scope),
      can_upload_images: !!Scope.contributor?(socket.assigns.current_scope)
    )
  end

  defp allow_images(%{assigns: %{can_upload_images: true}} = socket) do
    socket
    |> allow_upload(:images, @image_upload_opts)
    |> assign(upload_captions: %{}, upload_order: [])
  end

  defp allow_images(socket), do: socket

  # The buttons for these are only rendered for a signed-in viewer, but a
  # client can send the events anyway.
  @impl true
  def handle_event(event, _params, %{assigns: %{current_scope: nil}} = socket)
      when event in ~w(open_composer edit_note recover_composer save like_note unlike_note delete_note) do
    {:noreply, assign(socket, :notice, gettext("You must sign in to do that."))}
  end

  @impl true
  def handle_event("open_composer", %{"parent_uri" => uri} = params, socket) do
    socket.assigns
    |> reply_parent(uri)
    |> open_composer(params["trigger"], socket)
  end

  @impl true
  def handle_event("edit_note", %{"note_id" => id} = params, socket) do
    scope = socket.assigns.current_scope

    with %Entry{} = note <- Enum.find(socket.assigns.notes, &(&1.id == id)),
         :ok <- authorize_edit(note, scope),
         :ok <- not_tombstoned(note) do
      composer = %{mode: :edit, note: note, return_focus: params["trigger"]}
      {:noreply, start_composer(socket, composer, note.content || "")}
    else
      _ -> {:noreply, socket}
    end
  end

  # Sent by LiveView's form recovery after a reconnect remounts this view:
  # reopens the dialog that was open, with its text, if still allowed.
  @impl true
  def handle_event("recover_composer", %{"content" => content} = params, socket)
      when is_binary(content) do
    trimmed = String.trim(content)

    socket
    |> recovered_composer(params["composer_mode"], params["composer_target"])
    |> unsaved(trimmed, socket.assigns)
    |> reopen_composer(trimmed, content, params, socket)
  end

  def handle_event("recover_composer", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("close_composer", _params, socket) do
    {:noreply, socket |> stash_draft() |> reset_composer()}
  end

  # Keeps the typed text so re-renders (an upload finishing, a photo being
  # marked for removal) don't reset the textarea.
  @impl true
  def handle_event("validate", params, socket) do
    {:noreply, assign(socket, :composer_content, Map.get(params, "content", ""))}
  end

  @impl true
  def handle_event("toggle_image_removal", %{"image-id" => image_id}, socket) do
    {:noreply, update(socket, :removed_image_ids, &toggle_member(&1, image_id))}
  end

  @impl true
  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, handle_cancel_upload(socket, ref)}
  end

  @impl true
  def handle_event("save", %{"content" => content}, %{assigns: %{composer: composer}} = socket)
      when is_map(composer) do
    socket = assign(socket, :composer_content, content)

    save_when_uploaded(
      uploading?(Map.get(socket.assigns, :uploads)),
      composer.mode,
      content,
      socket
    )
  end

  def handle_event("save", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("like_note", %{"uri" => uri}, socket) do
    %{current_scope: scope, timezone: tz, root: root} = socket.assigns

    case Likes.like_entry(scope, uri, tz, Entries.Conversations.thread_uri(root)) do
      {:error, reason} when reason != :self_like ->
        {:noreply, assign(socket, :notice, gettext("Could not like that reply."))}

      _ ->
        {:noreply, assign(socket, :notice, nil)}
    end
  end

  @impl true
  def handle_event("unlike_note", %{"uri" => uri}, socket) do
    %{current_scope: scope, root: root} = socket.assigns
    Likes.unlike_entry(scope, uri, Entries.Conversations.thread_uri(root))
    {:noreply, assign(socket, :notice, nil)}
  end

  @impl true
  def handle_event("delete_note", %{"note_id" => id}, socket) do
    with {:ok, note} <- Entries.Notes.get_note(id),
         :ok <- authorize_edit(note, socket.assigns.current_scope) do
      Entries.tombstone_entry(note)
      {:noreply, socket |> assign(:notice, nil) |> focus_element("note-#{note.id}")}
    else
      {:error, :unauthorized} -> {:noreply, assign(socket, :notice, gettext("Not authorized."))}
      _ -> {:noreply, assign(socket, :notice, gettext("Reply not found."))}
    end
  end

  @impl true
  def handle_info({event, _payload}, socket)
      when event in [:note_created, :note_updated, :note_tombstoned, :note_deleted] do
    {:noreply, load_conversation(socket)}
  end

  @impl true
  def handle_info({event, _object_uri, _liker_uri}, socket)
      when event in [:entry_liked, :entry_unliked] do
    %{focus: focus, ancestors: ancestors, notes: notes} = socket.assigns

    {:noreply,
     socket |> assign_like_state([focus | ancestors] ++ notes) |> assign_fetched_notice()}
  end

  # Sent by BlockDialogComponent, which runs in this process.
  def handle_info({:blocked, _block}, socket), do: {:noreply, assign_blocked_uris(socket)}

  # Saving

  # Saving consumes the uploads, which can't happen while one is unfinished.
  defp save_when_uploaded(true, _mode, _content, socket) do
    {:noreply,
     assign(
       socket,
       :composer_error,
       gettext("Your photos are still uploading. Try again once they finish.")
     )}
  end

  defp save_when_uploaded(false, mode, content, socket), do: save(mode, content, socket)

  # The parent is looked up again: it may have been deleted since the dialog
  # opened.
  defp save(:reply, content, socket) do
    socket.assigns
    |> reply_parent(socket.assigns.composer.parent.uri)
    |> post_reply(content, socket)
  end

  defp save(:edit, content, socket) do
    %{current_scope: scope, composer: %{note: %{id: id}}} = socket.assigns

    with {:ok, note} <- Entries.Notes.get_note_with_author(id),
         :ok <- authorize_edit(note, scope),
         :ok <- not_tombstoned(note),
         {:ok, plan} <- edit_image_plan(socket, note),
         {:ok, updated} <- save_edit(scope, note, content, plan) do
      attached = consume_edit_uploads(socket, note)
      kept = length(note.entry_images) - length(plan.removed_ids)
      finish_edit(left_empty?(content, attached, kept), note, updated, plan, socket)
    else
      error -> {:noreply, assign(socket, :composer_error, edit_error_message(error))}
    end
  end

  defp post_reply(nil, _content, socket),
    do: {:noreply, assign(socket, :composer_error, gettext("That reply is no longer available."))}

  defp post_reply(parent, content, socket) do
    %{current_scope: scope, timezone: tz, root: root} = socket.assigns

    scope
    |> Entries.Notes.create_reply(
      parent,
      %{"content" => content, "published_tz" => tz},
      &CanonicalRoutes.note_uri/1,
      &CanonicalRoutes.note_url/1,
      allow_empty_content: done_uploads(socket) != [],
      announce: false,
      context: Entries.Conversations.thread_uri(root)
    )
    |> finish_post(content, socket)
  end

  defp finish_post({:ok, note}, content, socket) do
    attached = consume_reply_uploads(socket, note)
    finish_reply(left_empty?(content, attached, 0), note, socket)
  end

  defp finish_post({:error, changeset}, _content, socket) do
    {:noreply,
     assign(socket, :composer_error, save_error(gettext("Couldn't post your reply."), changeset))}
  end

  # A reply with no words is saved only because photos were coming. When none
  # of them could be used, it would be empty, so it is dropped before anyone
  # hears of it.
  defp finish_reply(true, note, socket) do
    Entries.Notes.discard_unannounced_note(note)
    {:noreply, assign(socket, :composer_error, unusable_photos())}
  end

  defp finish_reply(false, note, socket) do
    Entries.Notes.announce_note_created(note)
    {:noreply, socket |> drop_draft() |> close_after_save() |> focus_element("note-#{note.id}")}
  end

  # Likewise an edit that would leave the reply empty puts its words back and
  # removes none of its photos.
  defp finish_edit(true, note, updated, _plan, socket) do
    Entries.Notes.update_note(socket.assigns.current_scope, updated, %{"content" => note.content},
      allow_empty_content: true,
      announce: false
    )

    {:noreply, assign(socket, :composer_error, unusable_photos())}
  end

  defp finish_edit(false, note, updated, plan, socket) do
    Enum.each(plan.removed_ids, &Revix.Media.remove_image_from_entry(note.id, &1))
    Entries.Notes.announce_note_updated(updated)
    {:noreply, socket |> drop_draft() |> close_after_save() |> focus_element("note-#{note.id}")}
  end

  defp left_empty?(content, attached, kept) do
    String.trim(content) == "" and kept == 0 and Enum.all?(attached, &(&1 == :skipped))
  end

  # After a save the uploads have been consumed, so only the assigns reset; the
  # focus-element event wins over the dialog's own return of focus.
  defp close_after_save(socket) do
    assign(socket,
      composer: nil,
      composer_content: "",
      composer_error: nil,
      removed_image_ids: MapSet.new(),
      photos_dropped: false
    )
    |> reset_upload_meta()
  end

  # Closing without saving also drops pending uploads.
  defp reset_composer(socket) do
    socket
    |> close_after_save()
    |> cancel_pending_uploads()
  end

  defp reset_upload_meta(%{assigns: %{can_upload_images: true}} = socket),
    do: assign(socket, upload_captions: %{}, upload_order: [])

  defp reset_upload_meta(socket), do: socket

  defp cancel_pending_uploads(%{assigns: %{can_upload_images: true}} = socket) do
    Enum.reduce(socket.assigns.uploads.images.entries, socket, fn entry, acc ->
      cancel_upload(acc, :images, entry.ref)
    end)
  end

  defp cancel_pending_uploads(socket), do: socket

  defp open_composer(nil, _trigger, socket), do: {:noreply, socket}

  defp open_composer(parent, trigger, socket) do
    composer = %{mode: :reply, parent: parent, return_focus: trigger}
    {:noreply, start_composer(socket, composer, "")}
  end

  defp recovered_composer(socket, "reply", uri) do
    case reply_parent(socket.assigns, uri) do
      nil -> nil
      parent -> %{mode: :reply, parent: parent}
    end
  end

  defp recovered_composer(socket, "edit", id) do
    with %Entry{} = note <- Enum.find(socket.assigns.notes, &(&1.id == id)),
         :ok <- authorize_edit(note, socket.assigns.current_scope),
         :ok <- not_tombstoned(note) do
      %{mode: :edit, note: note}
    else
      _ -> nil
    end
  end

  defp recovered_composer(_socket, _mode, _target), do: nil

  # The socket can drop after a save lands but before its reply does; the
  # form then still holds text that is already sent.
  defp unsaved(nil, _trimmed, _assigns), do: nil

  defp unsaved(composer, trimmed, assigns),
    do: unsaved(composer, already_saved?(composer, trimmed, assigns))

  defp unsaved(_composer, true), do: nil
  defp unsaved(composer, false), do: composer

  defp already_saved?(%{mode: :edit, note: note}, trimmed, _assigns),
    do: same_text?(note, trimmed)

  defp already_saved?(%{mode: :reply, parent: %{uri: uri}}, trimmed, assigns) do
    me = assigns.current_scope.person.uri

    Enum.any?(assigns.notes, fn note ->
      note.in_reply_to_uri == uri and note.author_uri == me and is_nil(note.tombstoned_at) and
        same_text?(note, trimmed)
    end)
  end

  defp same_text?(note, trimmed), do: String.trim(note.content || "") == trimmed

  defp reopen_composer(nil, _trimmed, _content, _params, socket), do: {:noreply, socket}
  defp reopen_composer(_composer, "", _content, _params, socket), do: {:noreply, socket}

  # Uploads can't survive a reconnect, so the dialog says they were dropped.
  defp reopen_composer(composer, _trimmed, content, params, socket) do
    composer = Map.put(composer, :return_focus, params["composer_trigger"])

    {:noreply,
     socket
     |> start_composer(composer, content)
     |> assign(
       photos_dropped: params["composer_photos_dropped"] == "true",
       removed_image_ids: recovered_removals(composer, params["composer_removed"])
     )}
  end

  defp recovered_removals(%{mode: :edit, note: note}, ids) when is_list(ids) do
    note.entry_images
    |> Enum.map(& &1.image_id)
    |> Enum.filter(&(&1 in ids))
    |> MapSet.new()
  end

  defp recovered_removals(_composer, _ids), do: MapSet.new()

  # Opens the dialog for a target, keeping whatever was being written for the
  # one open before and bringing back this target's own draft, if it has one.
  defp start_composer(socket, composer, default_content) do
    socket = socket |> stash_draft() |> reset_composer()

    draft = Drafts.get(socket.assigns.drafts, composer, default_content)

    assign(socket,
      composer: composer,
      composer_content: draft.content,
      removed_image_ids: draft.removed_image_ids,
      photos_dropped: draft.photos_dropped?
    )
  end

  # Drafts are kept per target until saved, so closing the dialog (Escape, the
  # backdrop, Close) or opening another one never throws away typed words.
  # Photos can't be kept: their uploads are cancelled, and the draft remembers
  # to say so.
  defp stash_draft(%{assigns: %{composer: nil}} = socket), do: socket

  defp stash_draft(socket) do
    %{composer: composer, composer_content: content, removed_image_ids: removed} =
      socket.assigns

    draft = %{
      content: content,
      removed_image_ids: removed,
      photos_dropped?: pending_uploads?(Map.get(socket.assigns, :uploads))
    }

    update(socket, :drafts, &Drafts.put(&1, composer, draft))
  end

  defp drop_draft(%{assigns: %{composer: composer}} = socket),
    do: update(socket, :drafts, &Drafts.delete(&1, composer))

  # A reply's parent is the root entry or a note shown in this conversation,
  # so a client can't reply into another thread by naming its URI. A draft
  # takes no replies.
  defp reply_parent(%{root: root} = assigns, uri),
    do: reply_parent(Entry.draft?(root), assigns, uri)

  defp reply_parent(true, _assigns, _uri), do: nil
  defp reply_parent(false, %{root: %{uri: uri} = root}, uri), do: root

  defp reply_parent(false, %{notes: notes}, uri) do
    Enum.find(notes, &(&1.uri == uri and is_nil(&1.tombstoned_at)))
  end

  defp consume_reply_uploads(%{assigns: %{can_upload_images: true}} = socket, note),
    do: consume_uploads(socket, note.id, socket.assigns.current_scope.person.uri)

  defp consume_reply_uploads(_socket, _note), do: []

  # Works out which of the note's own images the edit removes, and refuses an
  # edit that would leave it with more images than it may have.
  defp edit_image_plan(socket, note) do
    removed_ids =
      note.entry_images
      |> Enum.map(& &1.image_id)
      |> Enum.filter(&MapSet.member?(socket.assigns.removed_image_ids, &1))

    total = length(note.entry_images) - length(removed_ids) + length(done_uploads(socket))

    within_image_limit(%{removed_ids: removed_ids, total: total})
  end

  defp within_image_limit(%{total: total}) when total > @max_images,
    do: {:error, :too_many_images}

  defp within_image_limit(plan), do: {:ok, plan}

  # Saves the text without announcing it, so the image changes land before
  # the broadcast and the federated Update.
  defp save_edit(scope, note, content, %{total: total}) do
    Entries.Notes.update_note(scope, note, %{"content" => content},
      allow_empty_content: total > 0,
      announce: false
    )
  end

  defp done_uploads(%{assigns: %{can_upload_images: true}} = socket),
    do: Enum.filter(socket.assigns.uploads.images.entries, & &1.done?)

  defp done_uploads(_socket), do: []

  defp consume_edit_uploads(%{assigns: %{can_upload_images: true}} = socket, note) do
    consume_uploads(
      socket,
      note.id,
      socket.assigns.current_scope.person.uri,
      length(note.entry_images),
      order: [],
      captions: %{}
    )
  end

  defp consume_edit_uploads(_socket, _note), do: []

  defp edit_error_message({:error, %Ecto.Changeset{} = changeset}),
    do: save_error(gettext("Couldn't save your edit."), changeset)

  defp edit_error_message({:error, :unauthorized}),
    do: gettext("You can only edit your own replies.")

  defp edit_error_message({:error, :tombstoned}), do: gettext("This reply has been deleted.")

  defp edit_error_message({:error, :too_many_images}),
    do: gettext("A reply can have at most %{count} photos.", count: @max_images)

  defp edit_error_message(_error), do: gettext("That reply is no longer available.")

  defp authorize_edit(%{author_uri: uri}, %Scope{person: %{uri: uri}}), do: :ok
  defp authorize_edit(_note, _scope), do: {:error, :unauthorized}

  defp not_tombstoned(%{tombstoned_at: nil}), do: :ok
  defp not_tombstoned(%{}), do: {:error, :tombstoned}

  # This LiveView is rendered inside a controller page, whose flash it can't
  # reach, so form errors are shown inline and say what went wrong.
  defp save_error(lead, %Ecto.Changeset{} = changeset) do
    details =
      changeset
      |> Ecto.Changeset.traverse_errors(&RevixWeb.CoreComponents.translate_error/1)
      |> Enum.flat_map(fn {field, messages} ->
        Enum.map(messages, &gettext("%{field} %{error}.", field: field_label(field), error: &1))
      end)

    Enum.join([lead | details], " ")
  end

  defp field_label(:content), do: gettext("Content")
  defp field_label(field), do: Phoenix.Naming.humanize(field)

  # Blocks

  # Only the owner sees which remote authors are blocked.
  defp assign_blocked_uris(%{assigns: assigns} = socket) do
    assign(socket, :blocked_uris, blocked_uris(assigns, Scope.owner?(assigns.current_scope)))
  end

  defp blocked_uris(%{focus: focus, ancestors: ancestors, notes: notes}, true) do
    [focus | ancestors]
    |> Kernel.++(notes)
    |> Enum.filter(&(&1.origin == :remote))
    |> Enum.map(& &1.author_uri)
    |> Enum.uniq()
    |> Blocks.blocked_among()
  end

  defp blocked_uris(_assigns, false), do: MapSet.new()

  # Likes

  defp assign_fetched_notice(socket) do
    %{focus: focus, current_scope: scope} = socket.assigns
    assign(socket, :show_fetched_notice, not is_nil(scope) and Fetched.temporary?(focus))
  end

  defp assign_like_state(socket, notes) do
    like_state = load_like_state(socket.assigns.current_scope, notes)
    assign(socket, liked_uris: like_state.liked_uris, like_counts: like_state.like_counts)
  end

  defp load_like_state(nil, _notes), do: %{liked_uris: MapSet.new(), like_counts: %{}}

  defp load_like_state(scope, notes) do
    uris = notes |> Enum.filter(&(&1.type == :note)) |> Enum.map(& &1.uri) |> Enum.uniq()

    %{
      liked_uris: uris |> Enum.filter(&Likes.liked_by?(scope.person.uri, &1)) |> MapSet.new(),
      like_counts: Likes.count_active_likes_by_object_uris(uris)
    }
  end

  defp focus_element(socket, id), do: push_event(socket, "focus-element", %{id: id})

  defp toggle_member(set, value) do
    if MapSet.member?(set, value), do: MapSet.delete(set, value), else: MapSet.put(set, value)
  end
end
