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
  dialog says so; drafts stashed for other replies are lost.
  """
  use RevixWeb, :live_view

  on_mount RevixWeb.Live.Locale

  import RevixWeb.Live.EntryHelpers

  alias Revix.Blocks
  alias Revix.Entries
  alias Revix.Entries.Conversation
  alias Revix.Entries.Entry
  alias Revix.Entries.Fetched
  alias Revix.Entries.InlineImages
  alias Revix.Likes
  alias Revix.People.Scope
  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.EntryPhotoComponents
  alias RevixWeb.Live.BrowserTimezone
  alias RevixWeb.Live.PersonAuth
  alias RevixWeb.Locale

  @max_images 4
  @row_action "btn btn-ghost btn-sm gap-1 max-sm:min-h-11 max-sm:min-w-11"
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

  defp composer_target(%{mode: :reply, parent: %{uri: uri}}), do: uri
  defp composer_target(%{mode: :edit, note: %{id: id}}), do: id

  # Opens the dialog for a target, keeping whatever was being written for the
  # one open before and bringing back this target's own draft, if it has one.
  defp start_composer(socket, composer, default_content) do
    socket = socket |> stash_draft() |> reset_composer()

    draft =
      Map.get(socket.assigns.drafts, draft_key(composer), %{
        content: default_content,
        removed_image_ids: MapSet.new(),
        photos_dropped?: false
      })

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

    update(socket, :drafts, &put_draft(&1, draft_key(composer), draft))
  end

  defp put_draft(drafts, key, draft), do: put_draft(drafts, key, draft, blank_draft?(draft))

  defp put_draft(drafts, key, _draft, true), do: Map.delete(drafts, key)
  defp put_draft(drafts, key, draft, false), do: Map.put(drafts, key, draft)

  defp blank_draft?(%{content: content, removed_image_ids: removed, photos_dropped?: dropped}),
    do: String.trim(content) == "" and MapSet.size(removed) == 0 and not dropped

  defp drop_draft(%{assigns: %{composer: composer}} = socket),
    do: update(socket, :drafts, &Map.delete(&1, draft_key(composer)))

  defp draft_key(%{mode: :reply, parent: %{uri: uri}}), do: {:reply, uri}
  defp draft_key(%{mode: :edit, note: %{id: id}}), do: {:edit, id}

  # A reply's parent is the root entry or a note shown in this conversation,
  # so a client can't reply into another thread by naming its URI.
  defp reply_parent(%{root: %{uri: uri} = root}, uri), do: root

  defp reply_parent(%{notes: notes}, uri) do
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

  # Helpers for the template

  defp focus_element(socket, id), do: push_event(socket, "focus-element", %{id: id})

  defp toggle_member(set, value) do
    if MapSet.member?(set, value), do: MapSet.delete(set, value), else: MapSet.put(set, value)
  end

  defp sign_in_path(nil), do: Locale.localize_path(~o"/people/signin")

  defp sign_in_path(return_to),
    do: Locale.localize_path(~o"/people/signin?#{[return_to: return_to]}")

  # A local checkin or post shows itself on its own page; here only its
  # replies. Everything else is shown in focus.
  defp note_focus?(%{root: %{uri: uri, origin: :local}, focus: %{uri: uri}}), do: false
  defp note_focus?(_assigns), do: true

  # A remote root has no page on its own server we want to send people to;
  # its local /notes page shows it with its replies.
  defp root_href(%Entry{origin: :remote, id: id}), do: Locale.localize_path(~o"/notes/#{id}")
  defp root_href(%Entry{url: url}), do: url

  defp unique_authors(notes) do
    notes
    |> Enum.filter(&is_nil(&1.tombstoned_at))
    |> Enum.map(& &1.author)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
  end

  defp own?(%{author_uri: uri}, %Scope{person: %{uri: uri}}), do: true
  defp own?(_note, _scope), do: false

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

  defp uploading?(%{images: %{entries: entries}}), do: Enum.any?(entries, &(not &1.done?))
  defp uploading?(_uploads), do: false

  defp pending_uploads?(%{images: %{entries: [_ | _]}}), do: true
  defp pending_uploads?(_uploads), do: false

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

  defp unusable_photos,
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

  defp note_avatar(%{author: nil} = assigns) do
    ~H"""
    <div class="avatar avatar-placeholder shrink-0" title={remote_handle(@author_uri)}>
      <div class={"w-#{@width} rounded-full bg-neutral text-neutral-content flex items-center justify-center"}>
        <.icon name="hero-user" class="w-1/2 h-1/2" />
      </div>
    </div>
    """
  end

  defp note_avatar(assigns) do
    ~H"""
    <.activity_avatar author={@author} width={@width} />
    """
  end

  # For use inside another link, where the profile link of `note_avatar/1`
  # can't nest.
  attr :author, :map, default: nil

  defp unlinked_avatar(%{author: nil} = assigns) do
    ~H"""
    <span class="w-6 h-6 shrink-0 rounded-full bg-neutral text-neutral-content flex items-center justify-center">
      <.icon name="hero-user" class="w-3 h-3" />
    </span>
    """
  end

  defp unlinked_avatar(assigns) do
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

  defp note_row(%{row: %{note: %{tombstoned_at: ts}}} = assigns) when not is_nil(ts) do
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

  defp note_row(assigns) do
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

  defp note_header(assigns) do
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

  defp note_body(assigns) do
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
  attr :show_original, :boolean, default: false

  defp note_actions(assigns) do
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

  defp reply_dialog(assigns) do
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
end
