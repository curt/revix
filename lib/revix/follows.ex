defmodule Revix.Follows do
  @moduledoc """
  Owns follows in both directions: requests, accepts, rejects, and undos, and
  who follows whom.
  """

  import Ecto.Query, warn: false
  alias Revix.Ecto.Base58Id
  alias Revix.Federation.ActivityIds
  alias Revix.Federation.Actors
  alias Revix.Follows.Follow
  alias Revix.Repo
  alias Revix.Workers.DeliverAcceptFollowWorker
  alias Revix.Workers.DeliverFollowWorker
  alias Revix.Workers.DeliverUndoFollowWorker

  ## Outbound (local person follows someone)

  def follow(%Revix.People.Scope{} = scope, target_uri) when is_binary(target_uri) do
    with {:ok, person} <- Actors.get_or_fetch_person_by_uri(target_uri) do
      do_follow_by_origin(scope.person.uri, person)
    end
  end

  defp do_follow_by_origin(actor_uri, %{uri: actor_uri}), do: {:error, :self_follow}

  # Following another local person completes immediately — both actors live here,
  # so there is nothing to federate. Accept on insert and skip the delivery worker.
  defp do_follow_by_origin(actor_uri, %{origin: :local, uri: target_uri}) do
    actor_uri
    |> get_follow_by_pair(target_uri)
    |> insert_or_refollow(actor_uri, target_uri, accepted: true)
    |> tap_ok(&broadcast_follow_update(&1.following_uri))
  end

  defp do_follow_by_origin(actor_uri, %{uri: target_uri}) do
    actor_uri
    |> get_follow_by_pair(target_uri)
    |> insert_or_refollow(actor_uri, target_uri, accepted: false)
    |> tap_ok(&enqueue_deliver_follow/1)
  end

  defp insert_or_refollow(nil, actor_uri, target_uri, opts) do
    id = Base58Id.autogenerate()

    %Follow{id: id}
    |> Follow.create_changeset(%{
      uri: Revix.URLs.follow_uri(id),
      follower_uri: actor_uri,
      following_uri: target_uri,
      origin: :local,
      accepted_at: accepted_at_for(Keyword.fetch!(opts, :accepted))
    })
    |> Repo.insert()
  end

  defp insert_or_refollow(
         %Follow{unfollowed_at: nil, rejected_at: nil} = follow,
         _actor_uri,
         _target_uri,
         _opts
       ),
       do: {:ok, follow}

  defp insert_or_refollow(%Follow{} = follow, _actor_uri, _target_uri, accepted: true) do
    follow |> Follow.local_refollow_changeset() |> Repo.update()
  end

  # A re-follow is a new Follow activity, so it gets a fresh id. Reusing the
  # old one would resend a legacy tag: id, or one the remote already handled.
  defp insert_or_refollow(%Follow{} = follow, _actor_uri, _target_uri, accepted: false) do
    follow
    |> Follow.refollow_changeset()
    |> Ecto.Changeset.put_change(:uri, Revix.URLs.follow_uri(Base58Id.autogenerate()))
    |> Repo.update()
  end

  def unfollow(%Revix.People.Scope{} = scope, following_uri) when is_binary(following_uri) do
    with {:ok, person} <- unfollow_target(following_uri) do
      scope.person.uri
      |> get_active_follow(person.uri)
      |> soft_delete_follow()
      |> tap_ok(&after_unfollow(&1, person.origin))
    end
  end

  # A blocked account is never fetched, but one that was followed before the
  # block is still stored, so it can be unfollowed.
  defp unfollow_target(uri) do
    uri
    |> Actors.get_or_fetch_person_by_uri()
    |> stored_if_blocked(uri)
  end

  defp stored_if_blocked({:error, :blocked}, uri), do: Revix.People.get_person_by_uri(uri)
  defp stored_if_blocked(result, _uri), do: result

  defp after_unfollow(follow, :local), do: broadcast_follow_update(follow.following_uri)
  defp after_unfollow(follow, _origin), do: enqueue_deliver_undo_follow(follow)

  defp soft_delete_follow(nil), do: {:error, :not_found}

  defp soft_delete_follow(%Follow{} = follow),
    do: follow |> Follow.unfollow_changeset() |> Repo.update()

  @doc "Accepts a request to follow the scope's person, and tells the follower."
  def accept_follow(%Revix.People.Scope{person: person}, follow_id) when is_binary(follow_id) do
    from(f in Follow,
      where: f.id == ^follow_id and f.following_uri == ^person.uri,
      where: f.origin == :remote and is_nil(f.unfollowed_at)
    )
    |> Repo.one()
    |> do_accept_follow()
    |> tap_ok(&enqueue_deliver_accept_follow/1)
  end

  defp do_accept_follow(nil), do: {:error, :not_found}

  defp do_accept_follow(%Follow{} = follow),
    do: follow |> Follow.accept_changeset() |> Repo.update()

  def accept_outbound_follow(follow_uri, actor_uri)
      when is_binary(follow_uri) and is_binary(actor_uri) do
    resolve_outbound_follow(follow_uri, actor_uri, &Follow.accept_changeset/1)
  end

  def reject_outbound_follow(follow_uri, actor_uri)
      when is_binary(follow_uri) and is_binary(actor_uri) do
    resolve_outbound_follow(follow_uri, actor_uri, &Follow.reject_changeset/1)
  end

  defp resolve_outbound_follow(follow_uri, actor_uri, changeset_fun) do
    follow_uri
    |> get_local_follow_by_uri()
    |> do_resolve_outbound_follow(actor_uri, changeset_fun)
  end

  defp do_resolve_outbound_follow(nil, _actor_uri, _changeset_fun), do: {:error, :not_found}

  defp do_resolve_outbound_follow(
         %Follow{following_uri: actor_uri} = follow,
         actor_uri,
         changeset_fun
       ),
       do: follow |> changeset_fun.() |> Repo.update()

  defp do_resolve_outbound_follow(_follow, _actor_uri, _changeset_fun),
    do: {:error, :actor_mismatch}

  ## Inbound (remote follows local)

  def upsert_inbound_follow(%{uri: uri, follower_uri: follower_uri, following_uri: following_uri}) do
    auto_accept = Application.get_env(:revix, :follows)[:auto_accept] != false

    # Locked, since an Undo may be handled at the same time.
    Repo.transact(fn ->
      follower_uri
      |> pair_query(following_uri)
      |> lock_one()
      |> undone_or_upsert(uri, follower_uri, following_uri, auto_accept)
    end)
    |> after_inbound_follow()
  end

  # Undone before it arrived, so it says nothing about the follow stored now.
  defp undone_or_upsert(follow, uri, follower_uri, following_uri, auto_accept) do
    if follow && ActivityIds.undone?(follow, uri) do
      {:ok, {:ignored, follow}}
    else
      with {:ok, follow} <- upsert_follow(follow, uri, follower_uri, following_uri, auto_accept),
           do: {:ok, {:stored, follow}}
    end
  end

  defp after_inbound_follow({:ok, {:stored, follow}}) do
    enqueue_accept_if_accepted(follow)
    broadcast_follow_update(follow.following_uri)
    {:ok, follow}
  end

  defp after_inbound_follow({:ok, {:ignored, follow}}), do: {:ok, follow}
  defp after_inbound_follow(error), do: error

  # Even one accepted earlier: asking again means they lost our Accept.
  defp enqueue_accept_if_accepted(%Follow{accepted_at: nil}), do: :ok
  defp enqueue_accept_if_accepted(%Follow{} = follow), do: enqueue_deliver_accept_follow(follow)

  defp upsert_follow(nil, uri, follower_uri, following_uri, auto_accept) do
    %Follow{id: Base58Id.autogenerate()}
    |> Follow.create_changeset(%{
      uri: uri,
      follower_uri: follower_uri,
      following_uri: following_uri,
      origin: :remote,
      accepted_at: accepted_at_for(auto_accept)
    })
    |> Repo.insert()
  end

  # The follower's latest id is the one an Accept must name and an Undo will use.
  defp upsert_follow(
         %Follow{unfollowed_at: nil} = follow,
         uri,
         _follower,
         _following,
         auto_accept
       ) do
    follow
    |> Follow.replace_uri_changeset(uri)
    |> Ecto.Changeset.change(accepted_at: follow.accepted_at || accepted_at_for(auto_accept))
    |> Repo.update()
  end

  defp upsert_follow(%Follow{} = follow, uri, _follower, _following, auto_accept) do
    follow
    |> Follow.refollow_changeset()
    |> Follow.uri_changeset(uri)
    |> Ecto.Changeset.change(accepted_at: accepted_at_for(auto_accept))
    |> Repo.update()
  end

  defp accepted_at_for(true), do: DateTime.utc_now(:second)
  defp accepted_at_for(false), do: nil

  @doc """
  Ends `follower_uri`'s follow of `following_uri` if it is stored under
  `follow_uri`. Without `following_uri`, ends all of theirs stored under that
  id, since one id may name several people. Returns the ended follows.

  An id that isn't the current one usually ends nothing: the follow may be a
  newer one. With `following_uri`, the id is remembered, so its Follow is
  ignored if it arrives late. `Revix.Federation.ActivityIds` has the rules.
  """
  def undo_inbound_follow_by_uri(follower_uri, follow_uri, following_uri \\ nil)
      when is_binary(follower_uri) and is_binary(follow_uri) do
    undoing(fn ->
      follower_uri
      |> named_query(follow_uri, following_uri)
      |> lock_all()
      |> Enum.flat_map(&undo_id(&1, follow_uri))
    end)
  end

  # Only the follower's own: an id is the sender's claim, not proof.
  defp named_query(follower_uri, follow_uri, nil),
    do:
      from(f in Follow,
        where: f.follower_uri == ^follower_uri,
        where: f.uri == ^follow_uri or ^follow_uri in f.earlier_uris
      )

  defp named_query(follower_uri, _follow_uri, following_uri),
    do: pair_query(follower_uri, following_uri)

  # The follows ended: this one or none.
  defp undo_id(%Follow{uri: uri, unfollowed_at: %DateTime{}}, uri), do: []

  defp undo_id(follow, uri),
    do: follow |> ActivityIds.undo(:uri, uri, active_since(follow)) |> apply_undo(follow)

  # One not yet accepted may be a re-follow, so `inserted_at` could be too old.
  defp active_since(%Follow{unfollowed_at: nil} = follow),
    do: follow.accepted_at || follow.updated_at

  defp active_since(_ended), do: nil

  defp apply_undo(:ended, follow), do: [end_follow(follow)]

  defp apply_undo({:kept, changeset}, _follow) do
    Repo.update!(changeset)
    []
  end

  @doc "Ends the pair's follow, whatever its id. Returns it in a list."
  def undo_inbound_follow(follower_uri, following_uri)
      when is_binary(follower_uri) and is_binary(following_uri) do
    undoing(fn ->
      follower_uri
      |> pair_query(following_uri)
      |> where([f], is_nil(f.unfollowed_at))
      |> lock_all()
      |> Enum.map(&end_follow/1)
    end)
  end

  defp end_follow(follow), do: follow |> Follow.unfollow_changeset() |> Repo.update!()

  # Commits even when nothing was undone, to keep a remembered id.
  defp undoing(fun) do
    {:ok, ended} = Repo.transaction(fun)
    Enum.each(ended, &broadcast_follow_update(&1.following_uri))
    ended_or_not_found(ended)
  end

  defp ended_or_not_found([]), do: {:error, :not_found}
  defp ended_or_not_found(ended), do: {:ok, ended}

  ## Queries

  # `token` is the last segment of the follow's URI. It starts as the row id,
  # but a re-follow mints a new one.
  def get_local_follow(token) do
    token |> Revix.URLs.follow_uri() |> get_local_follow_by_uri() |> follow_ok_or_not_found()
  end

  # An inbound follow we accepted: the record behind our Accept activity.
  def get_accepted_inbound_follow(id) do
    Follow
    |> where([f], f.id == ^id and f.origin == :remote and not is_nil(f.accepted_at))
    |> Repo.one()
    |> follow_ok_or_not_found()
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  def get_followers_for_person(person_uri, opts \\ []) do
    Follow
    |> where([f], f.following_uri == ^person_uri)
    |> where([f], is_nil(f.unfollowed_at))
    |> where([f], not is_nil(f.accepted_at))
    |> order_by([f], desc: f.inserted_at)
    |> maybe_limit(Keyword.get(opts, :limit))
    |> Repo.all()
  end

  @doc "Accepted followers to deliver to: every follower except blocked actors."
  def get_deliverable_followers(person_uri) do
    person_uri
    |> get_followers_for_person()
    |> Revix.Blocks.reject_blocked(& &1.follower_uri)
  end

  def get_following_for_person(person_uri, opts \\ []) do
    Follow
    |> where([f], f.follower_uri == ^person_uri)
    |> where([f], is_nil(f.unfollowed_at))
    |> where([f], is_nil(f.rejected_at))
    |> order_by([f], desc: f.inserted_at)
    |> maybe_limit(Keyword.get(opts, :limit))
    |> Repo.all()
  end

  def get_pending_followers_for_person(person_uri) do
    Repo.all(
      from f in Follow,
        where:
          f.following_uri == ^person_uri and
            is_nil(f.unfollowed_at) and
            is_nil(f.accepted_at),
        order_by: [desc: f.inserted_at]
    )
  end

  def followed_by_any_local?(actor_uri) when is_binary(actor_uri) do
    Repo.exists?(
      from f in Follow,
        join: p in Revix.People.Person,
        on: p.uri == f.follower_uri and p.origin == :local,
        where: f.following_uri == ^actor_uri and is_nil(f.unfollowed_at) and is_nil(f.rejected_at)
    )
  end

  @doc "The URIs among `following_uris` that `follower_uri` follows (accepted, active), as a set."
  def followed_among(_follower_uri, []), do: MapSet.new()

  def followed_among(follower_uri, following_uris) do
    from(f in Follow,
      where:
        f.follower_uri == ^follower_uri and f.following_uri in ^following_uris and
          is_nil(f.unfollowed_at) and not is_nil(f.accepted_at),
      select: f.following_uri
    )
    |> Repo.all()
    |> MapSet.new()
  end

  def follower_of?(nil, _following_uri), do: false

  def follower_of?(follower_uri, following_uri) do
    Repo.exists?(
      from f in Follow,
        where:
          f.follower_uri == ^follower_uri and
            f.following_uri == ^following_uri and
            is_nil(f.unfollowed_at) and
            not is_nil(f.accepted_at)
    )
  end

  def following?(nil, _following_uri), do: false

  def following?(follower_uri, following_uri) do
    Repo.exists?(
      from f in Follow,
        where:
          f.follower_uri == ^follower_uri and
            f.following_uri == ^following_uri and
            is_nil(f.unfollowed_at) and
            is_nil(f.rejected_at)
    )
  end

  ## PubSub

  def subscribe_to_follows(person_uri) do
    Phoenix.PubSub.subscribe(Revix.PubSub, "follows:#{person_uri}")
  end

  ## Private

  defp follow_ok_or_not_found(nil), do: {:error, :not_found}
  defp follow_ok_or_not_found(%Follow{} = follow), do: {:ok, follow}

  # Ids are unique only per follower: a remote follow may claim a local one's.
  defp get_local_follow_by_uri(uri), do: Repo.get_by(Follow, uri: uri, origin: :local)

  defp pair_query(follower_uri, following_uri),
    do:
      from(f in Follow,
        where: f.follower_uri == ^follower_uri and f.following_uri == ^following_uri
      )

  defp lock_one(query), do: query |> lock("FOR UPDATE") |> Repo.one()

  # In a fixed order, so two callers can't wait for each other.
  defp lock_all(query), do: query |> order_by(:id) |> lock("FOR UPDATE") |> Repo.all()

  defp get_follow_by_pair(follower_uri, following_uri),
    do: follower_uri |> pair_query(following_uri) |> Repo.one()

  defp get_active_follow(follower_uri, following_uri) do
    Repo.one(
      from f in Follow,
        where:
          f.follower_uri == ^follower_uri and
            f.following_uri == ^following_uri and
            is_nil(f.unfollowed_at) and
            is_nil(f.rejected_at)
    )
  end

  defp maybe_limit(query, nil), do: query
  defp maybe_limit(query, limit) when is_integer(limit), do: limit(query, ^limit)

  defp broadcast_follow_update(person_uri) do
    Phoenix.PubSub.broadcast(Revix.PubSub, "follows:#{person_uri}", :follows_updated)
  end

  defp enqueue_deliver_follow(follow) do
    %{"follow_id" => follow.id, "follow_uri" => follow.uri}
    |> DeliverFollowWorker.new()
    |> Oban.insert()
  end

  defp enqueue_deliver_undo_follow(follow) do
    %{"follow_id" => follow.id, "follow_uri" => follow.uri}
    |> DeliverUndoFollowWorker.new()
    |> Oban.insert()
  end

  defp enqueue_deliver_accept_follow(follow) do
    %{"follow_id" => follow.id, "follow_uri" => follow.uri}
    |> DeliverAcceptFollowWorker.new()
    |> Oban.insert()
  end

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end
