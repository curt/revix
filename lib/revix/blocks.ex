defmodule Revix.Blocks do
  @moduledoc """
  Owner-maintained blocks on remote actors and domains.

  A user block matches one actor URI exactly. A domain block matches its host
  and every subdomain of it. Inbound activity from a blocked actor is dropped,
  and creating a block can optionally purge the remote data already stored.
  """

  import Ecto.Query

  alias Revix.Blocks.Block
  alias Revix.Repo
  alias Revix.Workers.PurgeBlockedWorker

  def list_blocks do
    Block
    |> order_by([b], desc: b.inserted_at, desc: b.id)
    |> Repo.all()
  end

  def get_block(id), do: Repo.get(Block, id)

  def change_block(block \\ %Block{}, attrs \\ %{}), do: Block.changeset(block, attrs)

  def create_block(attrs, opts \\ []) do
    %Block{}
    |> Block.changeset(attrs)
    |> Repo.insert()
    |> maybe_enqueue_purge(Keyword.get(opts, :purge, false))
  end

  def delete_block(%Block{} = block), do: Repo.delete(block)

  def mark_purged(%Block{} = block, now \\ DateTime.utc_now()) do
    block
    |> Block.mark_purged_changeset(now)
    |> Repo.update()
  end

  def blocked?(uri) when is_binary(uri),
    do: blocked_host?(Block.normalize_uri(uri), host_of(uri))

  def blocked?(_), do: false

  def any_blocked?(uris), do: Enum.any?(uris, &blocked?/1)

  @doc "The block that matches an actor URI, or nil."
  def covering_block(uri) when is_binary(uri),
    do: covering_query(Block.normalize_uri(uri), host_of(uri))

  def covering_block(_), do: nil

  @doc "The URIs among `uris` that a block matches, as a set. Loads the blocks once."
  def blocked_among(uris) do
    blocks = list_blocks()
    uris |> Enum.filter(fn uri -> Enum.any?(blocks, &matches?(&1, uri)) end) |> MapSet.new()
  end

  @doc """
  Drops the items whose actor URI (given by `uri_fun`) a block matches.
  Loads the blocks once, so it suits filtering a list such as followers.
  """
  def reject_blocked(items, uri_fun) do
    blocks = list_blocks()
    Enum.reject(items, fn item -> Enum.any?(blocks, &matches?(&1, uri_fun.(item))) end)
  end

  def matches?(%Block{kind: :user, value: value}, uri), do: value == Block.normalize_uri(uri)

  def matches?(%Block{kind: :domain, value: domain}, uri) when is_binary(uri),
    do: domain in host_suffixes(host_of(uri))

  def matches?(%Block{kind: :domain}, _uri), do: false

  @doc """
  The domains an owner may block for an actor URI: its host, then each parent
  domain down to the registrable domain (e.g. `example.co.uk`, never `co.uk`).
  """
  def domain_options(uri) when is_binary(uri) do
    uri
    |> host_of()
    |> host_suffixes()
    |> Enum.reject(&Domainatrex.tld?/1)
  end

  def domain_options(_), do: []

  defp maybe_enqueue_purge({:ok, block} = ok, true) do
    %{block_id: block.id} |> PurgeBlockedWorker.new() |> Oban.insert!()
    ok
  end

  defp maybe_enqueue_purge(result, _purge?), do: result

  defp blocked_host?(_uri, nil), do: false
  defp blocked_host?(uri, host), do: uri |> matching(host) |> Repo.exists?()

  defp covering_query(_uri, nil), do: nil
  defp covering_query(uri, host), do: uri |> matching(host) |> first(:inserted_at) |> Repo.one()

  defp matching(uri, host) do
    Block
    |> where([b], b.kind == :user and b.value == ^uri)
    |> or_where([b], b.kind == :domain and b.value in ^host_suffixes(host))
  end

  defp host_of(uri), do: Block.normalize_host(URI.parse(uri).host)

  # "a.b.example.com" -> ["a.b.example.com", "b.example.com", "example.com", "com"]
  defp host_suffixes(nil), do: []

  defp host_suffixes(host) do
    labels = String.split(host, ".")

    for n <- length(labels)..1//-1 do
      labels |> Enum.take(-n) |> Enum.join(".")
    end
  end
end
