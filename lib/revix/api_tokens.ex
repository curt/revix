defmodule Revix.ApiTokens do
  @moduledoc """
  Owner-created bearer tokens for the import API.

  A token is shown once, when it is created; only its SHA-256 is stored. It
  carries scopes (only `"import"` for now), expires, and can be revoked. A
  token stops working once its person is no longer the owner.
  """

  import Ecto.Query

  alias Revix.ApiTokens.ApiToken
  alias Revix.People
  alias Revix.People.{Person, Scope}
  alias Revix.Repo

  @prefix "rvx_"

  def change_token(attrs \\ %{}), do: ApiToken.changeset(%ApiToken{}, attrs)

  @doc """
  Creates a token for the owner. Returns `{:ok, token, plain}`, where `plain`
  is the only copy of the token itself.
  """
  def create_token(scope, attrs, opts \\ [])

  def create_token(%Scope{role: :owner, person: person}, attrs, opts) do
    now = now(opts)
    plain = @prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    Repo.transact(fn ->
      case Repo.one(from p in Person, where: p.id == ^person.id, lock: "FOR UPDATE") do
        %Person{role: :owner} ->
          %ApiToken{person_id: person.id, token_hash: hash(plain)}
          |> ApiToken.changeset(attrs)
          |> put_expiry(now)
          |> Ecto.Changeset.put_change(:inserted_at, now)
          |> Ecto.Changeset.put_change(:updated_at, now)
          |> Repo.insert()

        _ ->
          {:error, :forbidden}
      end
    end)
    |> created(plain)
  end

  def create_token(_scope, _attrs, _opts), do: {:error, :forbidden}

  @doc "Issues a token only from a valid, recently authenticated owner session."
  def create_token_from_session(session_token, attrs) when is_binary(session_token) do
    case People.get_person_by_session_token(session_token) do
      {%Person{role: :owner} = person, _} ->
        if People.sudo_mode?(person, -10),
          do: create_token(Scope.for_person(person), attrs),
          else: {:error, :reauthenticate}

      _ ->
        {:error, :forbidden}
    end
  end

  def create_token_from_session(_session_token, _attrs), do: {:error, :forbidden}

  @doc false
  def revoke_person_tokens(person_id) do
    now = now([])

    Repo.update_all(
      from(t in ApiToken, where: t.person_id == ^person_id and is_nil(t.revoked_at)),
      set: [revoked_at: now, updated_at: now]
    )
  end

  @doc """
  Checks a presented token for `required_scope`. Returns
  `{:ok, token, person}` and records the use, or
  `{:error, :invalid | :revoked | :expired | :forbidden}`.
  """
  def verify_token(plain, required_scope, opts \\ [])

  def verify_token(plain, required_scope, opts) when is_binary(plain) do
    now = now(opts)

    ApiToken
    |> Repo.get_by(token_hash: hash(plain))
    |> check_token(required_scope, now)
    |> with_owner()
    |> record_use(now)
  end

  def verify_token(_plain, _required_scope, _opts), do: {:error, :invalid}

  def list_tokens(%Scope{person: person}) do
    Repo.all(
      from(t in ApiToken,
        where: t.person_id == ^person.id,
        order_by: [desc: t.inserted_at, desc: t.id]
      )
    )
  end

  def revoke_token(%Scope{person: person}, id, opts \\ []) do
    ApiToken
    |> Repo.get_by(id: id, person_id: person.id)
    |> revoke(now(opts))
  end

  defp put_expiry(%{valid?: false} = changeset, _now), do: changeset

  defp put_expiry(changeset, now) do
    days = Ecto.Changeset.get_field(changeset, :expires_in_days)
    Ecto.Changeset.put_change(changeset, :expires_at, DateTime.add(now, days, :day))
  end

  defp created({:ok, token}, plain), do: {:ok, token, plain}
  defp created(error, _plain), do: error

  defp check_token(nil, _scope, _now), do: {:error, :invalid}
  defp check_token(%ApiToken{revoked_at: %DateTime{}}, _scope, _now), do: {:error, :revoked}

  defp check_token(%ApiToken{} = token, scope, now),
    do: check_expiry(DateTime.compare(now, token.expires_at), token, scope)

  defp check_expiry(:lt, token, scope), do: check_scope(scope in token.scopes, token)
  defp check_expiry(_comparison, _token, _scope), do: {:error, :expired}

  defp check_scope(true, token), do: {:ok, token}
  defp check_scope(false, _token), do: {:error, :forbidden}

  defp with_owner({:ok, token}), do: owner(Repo.preload(token, :person))
  defp with_owner(error), do: error

  defp owner(%ApiToken{person: %{role: :owner} = person} = token), do: {:ok, token, person}
  defp owner(_token), do: {:error, :forbidden}

  defp record_use({:ok, token, person}, now) do
    {:ok, Repo.update!(Ecto.Changeset.change(token, last_used_at: now)), person}
  end

  defp record_use(error, _now), do: error

  defp revoke(nil, _now), do: {:error, :not_found}
  defp revoke(%ApiToken{revoked_at: %DateTime{}} = token, _now), do: {:ok, token}

  defp revoke(token, now),
    do: token |> Ecto.Changeset.change(revoked_at: now) |> Repo.update()

  defp hash(plain), do: :crypto.hash(:sha256, plain)

  defp now(opts), do: Keyword.get_lazy(opts, :now, fn -> DateTime.utc_now(:second) end)
end
