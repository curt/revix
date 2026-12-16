defmodule Revix.Federation.Actors do
  @moduledoc """
  Remote ActivityPub actors stored as local `Person` records: fetching an
  actor from its server, keeping it fresh, upserting it, and downloading its
  avatar.
  """
  import Ecto.Query, warn: false
  alias Revix.Ecto.Base58Id
  alias Revix.Federation.Origin
  alias Revix.Federation.SafeHttp
  alias Revix.People.Person
  alias Revix.Repo
  alias Revix.Workers.FetchRemoteAvatarWorker

  @avatar_max_bytes 2 * 1024 * 1024
  @avatar_timeout 10_000

  def get_or_fetch_person_by_uri(uri, opts \\ []) when is_binary(uri) do
    uri
    |> Revix.People.get_person_by_uri()
    |> unless_blocked(uri, opts)
  end

  # Local people are never blocked; a remote actor is checked before any
  # stored row is returned or the actor is fetched.
  defp unless_blocked({:ok, %Person{origin: :local}} = local, _uri, _opts), do: local

  defp unless_blocked(lookup, uri, opts),
    do: get_or_fetch_unless_blocked(lookup, uri, opts, Revix.Blocks.blocked?(uri))

  defp get_or_fetch_unless_blocked(_lookup, _uri, _opts, true), do: {:error, :blocked}

  defp get_or_fetch_unless_blocked(lookup, uri, opts, false) do
    force = Keyword.get(opts, :force_refresh, false)
    refresh_hours = Application.get_env(:revix, :federation)[:key_refresh_hours] || 24
    stale_cutoff = DateTime.add(DateTime.utc_now(), -refresh_hours * 3600, :second)

    maybe_refresh_person(lookup, uri, force, stale_cutoff)
  end

  defp maybe_refresh_person({:ok, person}, _uri, false, stale_cutoff) do
    if DateTime.before?(person.updated_at, stale_cutoff),
      do: refresh_remote_person(person.uri),
      else: {:ok, person}
  end

  defp maybe_refresh_person({:ok, person}, _uri, true, _stale_cutoff),
    do: refresh_remote_person(person.uri)

  defp maybe_refresh_person({:error, :not_found}, uri, _force, _stale_cutoff),
    do: refresh_remote_person(uri)

  defp refresh_remote_person(actor_uri) do
    with {:ok, actor} <- Revix.Federation.fetch_actor(actor_uri),
         {:ok, canonical_uri} <- same_origin_id(actor_uri, actor["id"]) do
      attrs = %{
        uri: canonical_uri,
        url: actor["url"],
        username: actor["preferredUsername"],
        display_name: actor["name"],
        summary_html: extract_summary(actor),
        public_key: extract_public_key(actor),
        public_key_id: extract_public_key_id(actor, canonical_uri),
        icon_url: extract_icon_url(actor)
      }

      upsert_remote_person(attrs)
    end
  end

  defp same_origin_id(actor_uri, nil), do: {:ok, actor_uri}

  defp same_origin_id(actor_uri, id) when is_binary(id) do
    actor_uri
    |> Origin.same?(id)
    |> canonical_id(id)
  end

  defp canonical_id(true, id), do: {:ok, id}
  defp canonical_id(false, _id), do: {:error, :actor_id_origin_mismatch}

  defp extract_public_key(%{"publicKey" => %{"publicKeyPem" => pem}}), do: pem
  defp extract_public_key(_), do: nil

  # Only a key on the actor's own host may speak for it.
  defp extract_public_key_id(%{"publicKey" => %{"id" => key_id}}, actor_uri)
       when is_binary(key_id) do
    if Origin.same?(key_id, actor_uri), do: key_id
  end

  defp extract_public_key_id(_actor, _actor_uri), do: nil

  @doc "The remote person whose actor document claims `key_id`, or nil."
  def get_person_by_public_key_id(key_id) when is_binary(key_id),
    do: Repo.one(from p in Person, where: p.public_key_id == ^key_id, limit: 1)

  # Inbound summaries arrive as HTML; keep them HTML but sanitize, the same
  # treatment entries give `content` → `content_html`. The Markdown source
  # (`summary`) stays local-only and is never populated for remote actors.
  defp extract_summary(%{"summary" => summary}) when is_binary(summary),
    do: Revix.Markdown.sanitize(summary)

  defp extract_summary(_), do: nil

  defp extract_icon_url(%{"icon" => %{"url" => url}}) when is_binary(url), do: url
  defp extract_icon_url(%{"icon" => url}) when is_binary(url), do: url
  defp extract_icon_url(_), do: nil

  def upsert_remote_person(attrs) when is_map(attrs) do
    id = Base58Id.autogenerate()

    result =
      %Person{}
      |> Person.remote_changeset(Map.put_new(attrs, :id, id))
      |> Repo.insert(
        on_conflict:
          {:replace,
           [
             :display_name,
             :summary_html,
             :username,
             :public_key,
             :public_key_id,
             :url,
             :updated_at
           ]},
        conflict_target: :uri,
        # Without it a refresh returns the attempted row, with an id never stored.
        returning: true
      )

    case result do
      {:ok, person} ->
        maybe_fetch_remote_avatar(person, attrs[:icon_url])
        {:ok, person}

      {:error, _} ->
        Revix.People.get_person_by_uri(attrs.uri)
    end
  end

  @doc """
  Downloads `icon_url` and stores it as `person`'s avatar. Returns `:ok`, or
  `{:error, reason}` for a failed download, a body over the size limit, or
  one that isn't a JPEG, GIF or PNG.
  """
  def store_remote_avatar(%Person{} = person, icon_url) when is_binary(icon_url) do
    with {:ok, body} <- download_avatar(icon_url),
         {:ok, upload} <- avatar_upload(ExImageInfo.seems?(body), body),
         {:ok, _} <- person |> Person.avatar_changeset(%{avatar: upload}) |> Repo.update() do
      :ok
    end
  end

  defp download_avatar(icon_url) do
    icon_url
    |> SafeHttp.get(
      retry: false,
      decode_body: false,
      max_body: @avatar_max_bytes,
      receive_timeout: @avatar_timeout,
      stub: :federation_req_plug
    )
    |> avatar_body()
  end

  defp avatar_body({:ok, %{status: 200, body: body}}), do: {:ok, body}
  defp avatar_body({:ok, %{status: status}}), do: {:error, {:http_status, status}}
  defp avatar_body({:error, _reason} = error), do: error

  defp avatar_upload(:jpeg, body), do: {:ok, %{filename: "avatar.jpg", binary: body}}

  defp avatar_upload(type, body) when type in [:gif, :png],
    do: {:ok, %{filename: "avatar.#{type}", binary: body}}

  defp avatar_upload(_type, _body), do: {:error, :not_an_image}

  # Downloaded by a job, so an inbox request never waits on an image server.
  defp maybe_fetch_remote_avatar(_person, nil), do: :ok

  defp maybe_fetch_remote_avatar(person, icon_url) do
    %{person_id: person.id, icon_url: icon_url}
    |> FetchRemoteAvatarWorker.new()
    |> Oban.insert()

    :ok
  end
end
