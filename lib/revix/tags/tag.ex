defmodule Revix.Tags.Tag do
  @moduledoc """
  A tag belonging to one author, attachable to that author's entries and
  traces. Slugs are unique per author, so authors never share a tag.
  """
  use Revix.Schema
  import Ecto.Changeset

  schema "tags" do
    field :uri, :string
    field :author_uri, :string
    field :name, :string
    field :slug, :string
    field :hashtag, :string
    field :content, :string
    field :content_html, :string
    field :origin, Revix.Ecto.Origin, default: :local

    has_one :author, Revix.People.Person, foreign_key: :uri, references: :author_uri

    timestamps()
  end

  @slug_format ~r/^[a-z0-9]+(?:-[a-z0-9]+)*$/
  @name_max 100

  @doc "The longest a tag name may be."
  def name_max, do: @name_max

  @doc "A new local tag. The slug comes from the name and is never cast."
  def create_changeset(tag, attrs) do
    tag
    |> cast(attrs, [:author_uri, :name, :content])
    |> validate_required([:author_uri, :name])
    |> validate_length(:name, max: @name_max)
    |> put_slug_from_name()
    |> validate_required([:slug])
    |> put_hashtag_from_name()
    |> unique_constraint([:author_uri, :slug], error_key: :slug)
    |> unique_hashtag()
    |> convert_content()
  end

  @doc "Changes the name and content. The slug changes only through `slug_changeset/2`."
  def update_changeset(tag, attrs) do
    tag
    |> cast(attrs, [:name, :content])
    |> validate_required([:name])
    |> validate_length(:name, max: @name_max)
    |> put_hashtag_from_name()
    |> unique_hashtag()
    |> convert_content()
  end

  @doc "Changes only the slug."
  def slug_changeset(tag, attrs) do
    tag
    |> cast(attrs, [:slug])
    |> validate_required([:slug])
    |> validate_format(:slug, @slug_format,
      message: "use only lowercase letters, digits, and hyphens"
    )
    |> validate_length(:slug, max: 200)
    |> unique_constraint([:author_uri, :slug], error_key: :slug)
  end

  @doc "A tag received over ActivityPub, as sent: no content; slug and hashtag given by the caller."
  def remote_changeset(tag, attrs) do
    tag
    |> cast(attrs, [:uri, :author_uri, :name, :slug, :hashtag])
    |> validate_required([:author_uri, :name, :slug, :hashtag])
    |> put_change(:origin, :remote)
  end

  @doc """
  The name as a hashtag: NFKC-normalized, keeping only letters, digits and
  underscores, which is what Mastodon reads as a hashtag. Sent as `#` plus this.
  """
  def hashtag_name(name) when is_binary(name),
    do: name |> :unicode.characters_to_nfkc_binary() |> String.replace(~r/[^\p{L}\p{N}_]/u, "")

  @doc """
  The hashtag name lowercased, or nil if nothing is left: the key that matches
  tags across authors and servers, unique per author.
  """
  def hashtag_key(name) when is_binary(name), do: name |> hashtag_name() |> downcase_or_nil()
  def hashtag_key(_name), do: nil

  defp downcase_or_nil(""), do: nil
  defp downcase_or_nil(hashtag), do: String.downcase(hashtag)

  @doc "The slug for a tag name."
  def slugify(name) when is_binary(name), do: Slug.slugify(name) || ""
  def slugify(_name), do: ""

  defp put_slug_from_name(changeset),
    do: put_slug(changeset, get_change(changeset, :name))

  defp put_slug(changeset, nil), do: changeset
  defp put_slug(changeset, name), do: put_change(changeset, :slug, blank_to_nil(slugify(name)))

  defp put_hashtag_from_name(changeset),
    do: put_hashtag(changeset, fetch_change(changeset, :name))

  defp put_hashtag(changeset, {:ok, name}), do: put_change(changeset, :hashtag, hashtag_key(name))
  defp put_hashtag(changeset, :error), do: changeset

  defp unique_hashtag(changeset),
    do:
      unique_constraint(changeset, [:author_uri, :hashtag],
        error_key: :name,
        message: "you already have this tag"
      )

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp convert_content(changeset),
    do: convert_content(changeset, fetch_change(changeset, :content))

  defp convert_content(changeset, :error), do: changeset
  defp convert_content(changeset, {:ok, nil}), do: put_change(changeset, :content_html, nil)

  defp convert_content(changeset, {:ok, content}),
    do: put_content_html(changeset, Revix.Markdown.to_safe_html(content))

  defp put_content_html(changeset, {:ok, html}), do: put_change(changeset, :content_html, html)

  defp put_content_html(changeset, {:error, _}),
    do: add_error(changeset, :content, "could not be converted to HTML")
end
