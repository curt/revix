defmodule Revix.Entries.Entry do
  @moduledoc """
  The entry row behind every check-in, post, note, and event, local or remote,
  and its changesets.
  """

  use Revix.Schema
  import Ecto.Changeset
  import Revix.Ecto.StorableText, only: [validate_storable: 2]
  alias Revix.ActivityPub.TagUri
  alias Revix.Ecto.EntryType
  alias Revix.Ecto.Origin
  alias Revix.Ecto.Visibility
  alias Revix.EntryPeople.EntryPerson
  alias Revix.EntryPlaces.EntryPlace
  alias Revix.People.Person
  alias Revix.Places.Place

  schema "entries" do
    field :uri, :string
    field :url, :string

    field :type, EntryType

    field :name, :string
    field :content, :string
    field :content_html, :string
    field :summary, :string
    field :summary_html, :string
    field :context, :string

    field :origin, Origin

    # Who may see a local checkin or post; fixed once published. Replies
    # follow their conversation's root.
    field :visibility, Visibility, default: :public

    # Set on a reply under a non-public root: that root's author, whose
    # followers the reply is addressed to. See `Entries.Conversations.addressed_as_conversation/1`.
    field :audience_author, :any, virtual: true

    # Published datetime - all three components
    field :published_at_utc, :utc_datetime
    field :published_at_local, :naive_datetime
    field :published_tz, :string

    # Starts datetime - all three components
    field :starts_at_utc, :utc_datetime
    field :starts_at_local, :naive_datetime
    field :starts_tz, :string

    # Ends datetime - all three components
    field :ends_at_utc, :utc_datetime
    field :ends_at_local, :naive_datetime
    field :ends_tz, :string

    field :modified_at_utc, :utc_datetime
    field :tombstoned_at, :utc_datetime
    field :fetched_at, :utc_datetime

    # URI-based references (no foreign key constraints)
    field :author_uri, :string
    field :in_reply_to_uri, :string
    field :place_uri, :string

    # Virtual associations (no foreign key constraints)
    has_one :author, Person, foreign_key: :uri, references: :author_uri
    has_one :in_reply_to, __MODULE__, foreign_key: :uri, references: :in_reply_to_uri
    has_one :place, Place, foreign_key: :uri, references: :place_uri

    has_many :replies, __MODULE__, foreign_key: :in_reply_to_uri, references: :uri

    has_many :companions, EntryPerson,
      foreign_key: :entry_uri,
      references: :uri,
      where: [type: :companion]

    has_many :entry_places, EntryPlace, foreign_key: :entry_uri, references: :uri

    has_many :entry_images, Revix.Media.EntryImage
    has_many :images, through: [:entry_images, :image]
    has_many :entry_traces, Revix.Traces.EntryTrace, preload_order: [asc: :position]
    has_many :traces, through: [:entry_traces, :trace]
    has_many :entry_tags, Revix.Tags.EntryTag
    many_to_many :tags, Revix.Tags.Tag, join_through: Revix.Tags.EntryTag

    timestamps()
  end

  @doc """
  Whether this is a local checkin or post not yet published. Remote entries
  may lack a publish time without being drafts.
  """
  def draft?(%__MODULE__{origin: :local, type: type, published_at_utc: nil})
      when type in [:checkin, :post],
      do: true

  def draft?(_entry), do: false

  def draft_post_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:content, :name, :visibility])
    |> validate_required([:visibility])
    |> render_text()
    |> set_context()
  end

  def publish_post_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:content, :name, :published_tz, :visibility])
    |> validate_required([:published_tz, :visibility])
    |> validate_timezone(:published_tz)
    |> render_text()
    |> set_post_published_at()
    |> set_context()
  end

  @doc """
  A checkin brought in from another system by `Revix.Imports`: its times are
  the original ones, given in UTC with the zone they happened in, and the
  local times are derived from those. Unlike `checkin_changeset/3`, neither
  the publish time nor the backdating window is applied.
  """
  def import_checkin_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:content, :published_at_utc, :published_tz, :starts_at_utc, :starts_tz])
    |> validate_required([:published_at_utc, :published_tz, :starts_at_utc, :starts_tz])
    |> validate_timezone(:published_tz)
    |> validate_timezone(:starts_tz)
    |> render_text()
    |> put_local_from_utc(:published_at_utc, :published_tz, :published_at_local)
    |> put_local_from_utc(:starts_at_utc, :starts_tz, :starts_at_local)
    |> ensure_context()
  end

  @doc "A post brought in by `Revix.Imports`; see `import_checkin_changeset/2`."
  def import_post_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:name, :content, :published_at_utc, :published_tz])
    |> validate_required([:published_at_utc, :published_tz])
    |> validate_timezone(:published_tz)
    |> render_text()
    |> put_local_from_utc(:published_at_utc, :published_tz, :published_at_local)
    |> ensure_context()
  end

  @doc """
  A note brought in by `Revix.Imports`, with its original time; its author,
  parent, and thread are set by the caller. See `import_checkin_changeset/2`.
  """
  def import_note_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:content, :published_at_utc, :published_tz])
    |> validate_required([:content, :published_at_utc, :published_tz])
    |> validate_timezone(:published_tz)
    |> render_text()
    |> put_local_from_utc(:published_at_utc, :published_tz, :published_at_local)
  end

  defp put_local_from_utc(%{valid?: false} = changeset, _utc, _tz, _local), do: changeset

  defp put_local_from_utc(changeset, utc_field, tz_field, local_field) do
    local =
      changeset
      |> get_field(utc_field)
      |> DateTime.shift_zone!(get_field(changeset, tz_field))
      |> DateTime.to_naive()

    put_change(changeset, local_field, local)
  end

  defp ensure_context(changeset), do: ensure_context(changeset, get_field(changeset, :context))
  defp ensure_context(changeset, nil), do: set_context(changeset)
  defp ensure_context(changeset, _context), do: changeset

  def publish_draft_post_changeset(entry, attrs) do
    entry
    |> cast(attrs, [:content, :name, :published_tz, :visibility])
    |> validate_required([:published_tz, :visibility])
    |> validate_timezone(:published_tz)
    |> render_text()
    |> set_post_published_at()
  end

  def update_post_changeset(entry, attrs, role \\ :user) do
    entry
    |> cast(attrs, [:content, :name])
    |> cast_draft_visibility(attrs)
    |> render_text()
    |> cast_post_datetime_fields(attrs, role)
    |> set_modified_at()
  end

  defp cast_post_datetime_fields(changeset, attrs, :owner) do
    changeset
    |> cast(attrs, [:published_tz])
    |> validate_timezone(:published_tz)
    |> rezone_published_at()
  end

  defp cast_post_datetime_fields(changeset, _attrs, _role), do: changeset

  defp set_post_published_at(%{valid?: false} = changeset), do: changeset
  defp set_post_published_at(changeset), do: set_published_at_fields(changeset, :published_tz)

  defp rezone_published_at(%{valid?: false} = changeset), do: changeset

  defp rezone_published_at(changeset) do
    case {get_change(changeset, :published_tz), get_field(changeset, :published_at_utc)} do
      {nil, _} ->
        changeset

      {_, nil} ->
        changeset

      {new_tz, utc} ->
        local = DateTime.shift_zone!(utc, new_tz) |> DateTime.to_naive()

        changeset
        |> put_change(:published_at_local, local)
        |> put_change(:published_tz, new_tz)
    end
  end

  def update_checkin_changeset(entry, attrs, role \\ :user) do
    entry
    |> cast(attrs, [:content])
    |> cast_draft_visibility(attrs)
    |> render_text()
    |> cast_datetime_fields(attrs, role)
    |> set_modified_at()
  end

  defp cast_datetime_fields(changeset, attrs, :owner) do
    changeset
    |> cast(attrs, [:starts_at_local, :starts_tz])
    |> validate_not_cleared([:starts_at_local, :starts_tz])
    |> validate_timezone(:starts_tz)
    |> compute_starts_at_utc()
  end

  defp cast_datetime_fields(changeset, _attrs, _role), do: changeset

  def comment_changeset(entry, attrs, opts \\ []) do
    entry
    |> cast(attrs, [:content, :published_tz])
    |> validate_required(comment_required_fields(opts))
    |> validate_timezone(:published_tz)
    |> render_text()
    |> set_comment_published_at()
    |> set_comment_context()
  end

  defp comment_required_fields(opts) do
    if Keyword.get(opts, :allow_empty_content, false),
      do: [:published_tz],
      else: [:content, :published_tz]
  end

  def inbound_note_changeset(entry, attrs) do
    entry
    |> cast(attrs, [
      :uri,
      :url,
      :author_uri,
      :content_html,
      :in_reply_to_uri,
      :context,
      :published_at_utc,
      :modified_at_utc,
      :place_uri,
      :starts_at_utc,
      :starts_at_local,
      :starts_tz
    ])
    |> validate_required([:uri, :url, :author_uri])
    |> validate_same_origin_as_author()
    |> unique_constraint(:uri)
    |> sanitize_inbound_html()
    |> set_inbound_published_fields()
    |> set_inbound_starts_fields()
  end

  # A remote note arrives as HTML. It's stored, sanitized, as the rendered copy;
  # `content` holds only local Markdown source, so it stays empty.
  defp sanitize_inbound_html(changeset) do
    changeset
    |> update_change(:content_html, &Revix.Markdown.sanitize/1)
    |> put_change(:content, nil)
  end

  # A remote server may only create notes it hosts, so a note can't claim a URI
  # on another server (including this one) before the real object arrives.
  defp validate_same_origin_as_author(changeset) do
    author_uri = get_field(changeset, :author_uri)

    validate_change(changeset, :uri, fn :uri, uri ->
      uri
      |> Revix.Federation.Origin.same?(author_uri)
      |> origin_errors()
    end)
  end

  defp origin_errors(true), do: []
  defp origin_errors(false), do: [uri: "must be on the author's server"]

  # The DB requires all three published fields to be null together or non-null together.
  # Remote notes supply only a UTC timestamp, so we derive local (naive UTC) and use "UTC" as tz.
  # An object that doesn't say when it was published keeps the stored time.
  defp set_inbound_published_fields(changeset) do
    case get_field(changeset, :published_at_utc) do
      nil ->
        delete_change(changeset, :published_at_utc)

      %DateTime{} = utc ->
        changeset
        |> put_change(:published_at_local, DateTime.to_naive(utc))
        |> put_change(:published_tz, "UTC")
    end
  end

  # Same three-field constraint applies to starts_at_*.
  # If only starts_at_utc is supplied, derive local and tz from it.
  defp set_inbound_starts_fields(changeset) do
    case get_field(changeset, :starts_at_utc) do
      nil ->
        changeset

      %DateTime{} = utc ->
        changeset
        |> put_change(:starts_at_local, DateTime.to_naive(utc))
        |> put_change(:starts_tz, "UTC")
    end
  end

  def update_comment_changeset(entry, attrs, opts \\ []) do
    entry
    |> cast(attrs, [:content])
    |> validate_required(comment_required_fields(opts) -- [:published_tz])
    |> render_text()
    |> set_modified_at()
  end

  def checkin_changeset(entry, attrs, role) do
    entry
    |> cast(attrs, [:content, :starts_at_local, :starts_tz, :visibility])
    |> validate_required([:starts_at_local, :starts_tz, :visibility])
    |> validate_timezone(:starts_tz)
    |> render_text()
    |> compute_starts_at_utc()
    |> validate_starts_at_window(role)
    |> set_published_at()
    |> set_context()
  end

  def draft_checkin_changeset(entry, attrs, role) do
    entry
    |> cast(attrs, [:content, :starts_at_local, :starts_tz, :visibility])
    |> validate_required([:starts_at_local, :starts_tz, :visibility])
    |> validate_timezone(:starts_tz)
    |> render_text()
    |> compute_starts_at_utc()
    |> validate_starts_at_window(role)
    |> set_context()
  end

  def publish_checkin_changeset(entry) do
    entry
    |> change()
    |> set_published_at()
  end

  def tombstone_changeset(entry) do
    entry
    |> change()
    |> put_change(:tombstoned_at, DateTime.utc_now(:second))
  end

  defp validate_not_cleared(changeset, fields),
    do: validate_required(changeset, Enum.filter(fields, &changed?(changeset, &1)))

  # Published entries keep their visibility: copies may already be out.
  defp cast_draft_visibility(%{data: %{published_at_utc: nil}} = changeset, attrs),
    do: changeset |> cast(attrs, [:visibility]) |> validate_required([:visibility])

  defp cast_draft_visibility(changeset, _attrs), do: changeset

  defp validate_timezone(changeset, field) do
    validate_change(changeset, field, fn _, tz ->
      if tz in Tzdata.zone_list() do
        []
      else
        [{field, "is not a valid timezone"}]
      end
    end)
  end

  defp render_text(changeset) do
    changeset
    |> validate_storable([:name, :content])
    |> convert_content(fetch_change(changeset, :content))
  end

  defp convert_content(changeset, :error), do: changeset

  # Clearing the text (an image-only comment) must clear the rendered copy too.
  defp convert_content(changeset, {:ok, nil}), do: put_change(changeset, :content_html, nil)

  defp convert_content(changeset, {:ok, content}),
    do: put_change(changeset, :content_html, Revix.Markdown.to_entry_html(content))

  defp compute_starts_at_utc(%{valid?: false} = changeset), do: changeset

  defp compute_starts_at_utc(changeset) do
    case {get_field(changeset, :starts_at_local), get_field(changeset, :starts_tz)} do
      {local, tz} when not is_nil(local) and not is_nil(tz) ->
        utc = local |> Revix.LocalTime.to_datetime(tz) |> DateTime.shift_zone!("Etc/UTC")
        put_change(changeset, :starts_at_utc, utc)

      _ ->
        changeset
    end
  end

  defp set_published_at(%{valid?: false} = changeset), do: changeset
  defp set_published_at(changeset), do: set_published_at_fields(changeset, :starts_tz)

  defp set_context(changeset) do
    {_id, convo_uri} = TagUri.generate("convo")
    put_change(changeset, :context, convo_uri)
  end

  def reply?(%__MODULE__{in_reply_to_uri: uri}) when not is_nil(uri), do: true
  def reply?(_), do: false

  def top_level?(%__MODULE__{in_reply_to_uri: nil}), do: true
  def top_level?(_), do: false

  @doc """
  When `entry` was last edited, if that came after publishing (or it was never
  published); otherwise nil.
  """
  def edited_at(%{modified_at_utc: nil}), do: nil
  def edited_at(%{modified_at_utc: modified, published_at_utc: nil}), do: modified

  def edited_at(%{modified_at_utc: modified, published_at_utc: published}),
    do: if(DateTime.after?(modified, published), do: modified)

  defp set_modified_at(%{valid?: false} = changeset), do: changeset

  defp set_modified_at(changeset),
    do: put_change(changeset, :modified_at_utc, DateTime.utc_now(:second))

  defp set_comment_published_at(%{valid?: false} = changeset), do: changeset
  defp set_comment_published_at(changeset), do: set_published_at_fields(changeset, :published_tz)

  defp set_published_at_fields(changeset, tz_field) do
    case get_field(changeset, tz_field) do
      nil ->
        changeset

      tz ->
        now_utc = DateTime.utc_now(:second)
        now_local = DateTime.shift_zone!(now_utc, tz) |> DateTime.to_naive()

        changeset
        |> put_change(:published_at_utc, now_utc)
        |> put_change(:published_at_local, now_local)
        |> put_change(:published_tz, tz)
    end
  end

  # For top-level comments, context == in_reply_to_uri (the checkin URI).
  # For replies, context is already set on the struct to the checkin URI and
  # must not be overwritten with in_reply_to_uri (which would be the parent note URI).
  defp set_comment_context(changeset) do
    case get_field(changeset, :context) do
      nil -> set_context_from_field(changeset, :in_reply_to_uri)
      _already_set -> changeset
    end
  end

  defp set_context_from_field(changeset, field) do
    case get_field(changeset, field) do
      nil -> changeset
      value -> put_change(changeset, :context, value)
    end
  end

  defp validate_starts_at_window(changeset, :owner), do: changeset

  defp validate_starts_at_window(%{valid?: false} = changeset, _role), do: changeset

  defp validate_starts_at_window(changeset, _role) do
    validate_change(changeset, :starts_at_utc, fn _, starts_at_utc ->
      lookback = Application.get_env(:revix, :entry)[:checkin_lookback_hours] || 24
      now = DateTime.utc_now()
      earliest = DateTime.add(now, -lookback, :hour)

      cond do
        DateTime.compare(starts_at_utc, now) == :gt ->
          [{:starts_at_local, "must be in the past"}]

        DateTime.compare(starts_at_utc, earliest) == :lt ->
          [{:starts_at_local, "must be within the last #{lookback} hours"}]

        true ->
          []
      end
    end)
  end
end
