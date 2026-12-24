defmodule Revix.AppAuth do
  @moduledoc """
  OAuth 2.0 authorization codes and grants for native apps (RFC 6749 with
  PKCE, S256 only).

  A signed-in person approves an app, which gets a one-minute, single-use
  code; the app swaps it, with its PKCE verifier, for a grant: an access
  token (one hour) and a refresh token (60 days, renewed on each use).
  Refreshing rotates both. The replaced refresh token may be retried for a
  minute, in case the response was lost, and rotates again; after that it
  revokes the grant, since only a copy could still hold it. So does a token
  that such a retry superseded: two holders are refreshing. Tokens and codes
  are stored only as SHA-256 hashes.
  """

  import Ecto.Query

  alias Revix.AppAuth.{AuthCode, Client, Grant}
  alias Revix.Repo

  @scopes ["read", "write"]
  @code_seconds 60
  @access_seconds 3600
  @refresh_days 60
  @refresh_retry_seconds 60
  @device_name_max 100

  @doc "The scopes an app may ask for."
  def scopes, do: @scopes

  @doc """
  Checks an authorization request's params. Returns `{:ok, request}` for
  `create_code/3`, or `{:error, reason}`. `:invalid_client` and
  `:invalid_redirect_uri` must not redirect back to the app; the other
  reasons are RFC 6749 error codes to send to its redirect URI.
  """
  def validate_authorization(params) do
    with {:ok, client} <- Client.fetch(params["client_id"]),
         {:ok, redirect_uri} <- registered_redirect(client, params["redirect_uri"]),
         {:ok, state} <- state(params["state"]),
         :ok <- response_type(params["response_type"]),
         {:ok, challenge} <- challenge(params["code_challenge"], params["code_challenge_method"]),
         {:ok, scopes} <- parse_scopes(params["scope"]) do
      {:ok,
       %{
         client: client,
         redirect_uri: redirect_uri,
         scopes: scopes,
         code_challenge: challenge,
         state: state
       }}
    end
  end

  defp registered_redirect(%Client{redirect_uris: uris}, uri) do
    if uri in uris, do: {:ok, uri}, else: {:error, :invalid_redirect_uri}
  end

  defp state(state) when is_nil(state) or is_binary(state), do: {:ok, state}
  defp state(_state), do: {:error, :invalid_request}

  defp response_type("code"), do: :ok
  defp response_type(_type), do: {:error, :unsupported_response_type}

  defp challenge(challenge, "S256") when is_binary(challenge) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, challenge),
      do: {:ok, challenge},
      else: {:error, :invalid_request}
  end

  defp challenge(_challenge, _method), do: {:error, :invalid_request}

  defp parse_scopes(scope) when is_binary(scope) do
    requested = String.split(scope)

    if requested != [] and Enum.all?(requested, &(&1 in @scopes)),
      do: {:ok, Enum.filter(@scopes, &(&1 in requested))},
      else: {:error, :invalid_scope}
  end

  defp parse_scopes(_scope), do: {:error, :invalid_scope}

  @doc """
  Issues a code for the person in `scope` approving a validated `request`.
  Returns `{:ok, code}`; only its hash is stored.
  """
  def create_code(%{person: person}, request, opts \\ []) do
    now = now(opts)
    code = token("rvxc_")

    Repo.insert!(%AuthCode{
      person_id: person.id,
      code_hash: hash(code),
      client_id: request.client.id,
      redirect_uri: request.redirect_uri,
      scopes: request.scopes,
      code_challenge: request.code_challenge,
      expires_at: DateTime.add(now, @code_seconds),
      inserted_at: now,
      updated_at: now
    })

    {:ok, code}
  end

  @doc """
  The `authorization_code` grant: swaps a code, with the PKCE verifier, the
  client and the redirect URI it was issued for, for a new grant's tokens.
  A code is used up by any attempt. Optional `"device_name"` names the
  grant. Returns `{:ok, tokens}` or `{:error, :invalid_request | :invalid_grant}`.
  """
  def exchange_code(params, opts \\ []) do
    now = now(opts)

    with {:ok, fields} <-
           required(params, ["code", "code_verifier", "client_id", "redirect_uri"]),
         :ok <- verifier_format(fields["code_verifier"]),
         :ok <- storable(params["device_name"]),
         {:ok, code} <- take_code(fields["code"], now),
         :ok <- matching_code(code, fields),
         {:ok, client} <- Client.fetch(code.client_id) do
      code
      |> new_grant(device_name(params["device_name"], client), now)
      |> issue_tokens(now)
    end
  end

  @doc """
  The `refresh_token` grant: rotates both tokens and extends the refresh
  token. The refresh token it replaced rotates again within a minute of
  that refresh, and later revokes the grant, as does one a retry superseded.
  Returns `{:ok, tokens}` or `{:error, :invalid_request | :invalid_grant}`.
  """
  def refresh_tokens(params, opts \\ []) do
    now = now(opts)

    with {:ok, fields} <- required(params, ["refresh_token", "client_id"]) do
      Repo.transact(fn ->
        fields["refresh_token"]
        |> hash()
        |> lock_grant_by_refresh()
        |> refresh(fields["client_id"], now)
      end)
      |> refreshed()
    end
  end

  defp lock_grant_by_refresh(refresh_hash) do
    query =
      from g in Grant,
        where: ^refresh_token_match(refresh_hash),
        lock: "FOR UPDATE"

    {refresh_hash, Repo.one(query)}
  end

  # The current refresh token, the one it replaced, or one a retry superseded.
  defp refresh_token_match(token_hash) do
    dynamic(
      [g],
      g.refresh_token_hash == ^token_hash or g.previous_refresh_token_hash == ^token_hash or
        fragment("? @> ARRAY[?]::bytea[]", g.superseded_refresh_token_hashes, ^token_hash)
    )
  end

  defp refresh({_hash, nil}, _client_id, _now), do: {:error, :invalid_grant}

  defp refresh({hash, %Grant{refresh_token_hash: hash} = grant}, client_id, now) do
    rotate(grant, client_id, now, previous_refresh_token_hash: hash, refreshed_at: now)
  end

  # A retry whose first response was lost: rotate again, keeping the window.
  # Remember the token this supersedes, since its holder isn't the one retrying.
  defp refresh({hash, %Grant{previous_refresh_token_hash: hash} = grant}, client_id, now) do
    superseded = [grant.refresh_token_hash | grant.superseded_refresh_token_hashes]

    if retry?(grant, now),
      do: rotate(grant, client_id, now, superseded_refresh_token_hashes: superseded),
      else: reused(grant, now)
  end

  defp refresh({_superseded, grant}, _client_id, now), do: reused(grant, now)

  defp rotate(grant, client_id, now, changes) do
    if grant.client_id == client_id and live?(grant, now),
      do: issue_tokens(grant, now, changes),
      else: {:error, :invalid_grant}
  end

  defp retry?(%Grant{refreshed_at: %DateTime{} = at}, now),
    do: DateTime.diff(now, at) <= @refresh_retry_seconds

  defp retry?(_grant, _now), do: false

  # Only a copy could still hold the replaced token, so neither may go on.
  # The revocation must commit, so this isn't an error until after the transaction.
  defp reused(grant, now) do
    {:ok, _grant} = revoke(grant, now)
    {:ok, :reused}
  end

  defp refreshed({:ok, :reused}), do: {:error, :invalid_grant}
  defp refreshed(result), do: result

  defp live?(grant, now),
    do: is_nil(grant.revoked_at) and DateTime.before?(now, grant.refresh_expires_at)

  @doc """
  Checks a presented access token for `required_scope`. Returns
  `{:ok, grant, person}` and records the use, or
  `{:error, :invalid | :expired | :insufficient_scope}`.
  """
  def verify_access_token(plain, required_scope, opts \\ [])

  def verify_access_token(plain, required_scope, opts) when is_binary(plain) do
    now = now(opts)

    Grant
    |> Repo.get_by(access_token_hash: hash(plain))
    |> check_access(required_scope, now)
  end

  def verify_access_token(_plain, _required_scope, _opts), do: {:error, :invalid}

  defp check_access(nil, _scope, _now), do: {:error, :invalid}
  defp check_access(%Grant{revoked_at: %DateTime{}}, _scope, _now), do: {:error, :invalid}

  defp check_access(grant, scope, now) do
    cond do
      not DateTime.before?(now, grant.access_expires_at) -> {:error, :expired}
      scope not in grant.scopes -> {:error, :insufficient_scope}
      true -> record_use(grant, now)
    end
  end

  defp record_use(grant, now) do
    grant = grant |> Ecto.Changeset.change(last_used_at: now) |> Repo.update!()
    {:ok, grant, Repo.preload(grant, :person).person}
  end

  @doc """
  Revokes the grant of a presented access or refresh token (RFC 7009).
  Unknown tokens and other clients' tokens are ignored, so the answer is
  `:ok` either way, or `{:error, :invalid_request}` without a token and client.
  """
  def revoke_token(params, opts \\ []) do
    with {:ok, %{"token" => plain, "client_id" => client_id}} <-
           required(params, ["token", "client_id"]) do
      token_hash = hash(plain)

      from(g in Grant,
        where: g.client_id == ^client_id,
        where:
          ^dynamic([g], g.access_token_hash == ^token_hash or ^refresh_token_match(token_hash))
      )
      |> Repo.one()
      |> revoke(now(opts))

      :ok
    end
  end

  @doc "The person's grants that still work, most recently used first."
  def list_grants(%{person: person}, opts \\ []) do
    now = now(opts)

    Repo.all(
      from g in Grant,
        where: g.person_id == ^person.id and is_nil(g.revoked_at) and g.refresh_expires_at > ^now,
        order_by: [desc: g.last_used_at, desc: g.id]
    )
  end

  @doc "Revokes one of the person's grants: `{:ok, grant}` or `{:error, :not_found}`."
  def revoke_grant(%{person: person}, id, opts \\ []) do
    Grant
    |> Repo.get_by(id: id, person_id: person.id)
    |> revoke(now(opts))
  end

  @doc "Revokes all of a person's grants, as when every session ends. Returns the count."
  def revoke_person_grants(person_id, opts \\ []) do
    now = now(opts)

    {count, _} =
      Repo.update_all(
        from(g in Grant, where: g.person_id == ^person_id and is_nil(g.revoked_at)),
        set: [revoked_at: now, updated_at: now]
      )

    count
  end

  @doc "Deletes expired codes and grants that are expired or revoked. Returns `{:ok, count}`."
  def purge_expired(opts \\ []) do
    now = now(opts)
    {codes, _} = Repo.delete_all(from c in AuthCode, where: c.expires_at <= ^now)

    {grants, _} =
      Repo.delete_all(
        from g in Grant, where: not is_nil(g.revoked_at) or g.refresh_expires_at <= ^now
      )

    {:ok, codes + grants}
  end

  defp revoke(nil, _now), do: {:error, :not_found}
  defp revoke(%Grant{revoked_at: %DateTime{}} = grant, _now), do: {:ok, grant}

  defp revoke(grant, now),
    do: grant |> Ecto.Changeset.change(revoked_at: now, updated_at: now) |> Repo.update()

  defp required(params, keys) do
    fields = Map.take(params, keys)

    if Enum.all?(keys, &(is_binary(fields[&1]) and fields[&1] != "" and storable?(fields[&1]))),
      do: {:ok, fields},
      else: {:error, :invalid_request}
  end

  # Postgres can't store a NUL.
  defp storable?(text), do: not String.contains?(text, "\0")

  defp storable(name) when is_binary(name),
    do: if(storable?(name), do: :ok, else: {:error, :invalid_request})

  defp storable(_name), do: :ok

  defp verifier_format(verifier) do
    if Regex.match?(~r/\A[A-Za-z0-9\-._~]{43,128}\z/, verifier),
      do: :ok,
      else: {:error, :invalid_request}
  end

  # Deleting the row is what makes the code single use, even under races.
  defp take_code(plain, now) do
    from(c in AuthCode, where: c.code_hash == ^hash(plain), select: c)
    |> Repo.delete_all()
    |> live_code(now)
  end

  defp live_code({1, [code]}, now) do
    if DateTime.before?(now, code.expires_at), do: {:ok, code}, else: {:error, :invalid_grant}
  end

  defp live_code(_deleted, _now), do: {:error, :invalid_grant}

  defp matching_code(code, fields) do
    if code.client_id == fields["client_id"] and code.redirect_uri == fields["redirect_uri"] and
         pkce_match?(fields["code_verifier"], code.code_challenge),
       do: :ok,
       else: {:error, :invalid_grant}
  end

  defp pkce_match?(verifier, challenge) do
    :sha256
    |> :crypto.hash(verifier)
    |> Base.url_encode64(padding: false)
    |> Plug.Crypto.secure_compare(challenge)
  end

  defp device_name(name, client) when is_binary(name) do
    case String.trim(name) do
      "" -> client.name
      trimmed -> String.slice(trimmed, 0, @device_name_max)
    end
  end

  defp device_name(_name, client), do: client.name

  defp new_grant(code, device_name, now) do
    %Grant{
      person_id: code.person_id,
      client_id: code.client_id,
      device_name: device_name,
      scopes: code.scopes,
      inserted_at: now
    }
  end

  # Gives the grant fresh tokens, saves it, and returns the token response.
  defp issue_tokens(grant, now, changes \\ []) do
    access = token("rvxa_")
    refresh = token("rvxr_")

    grant
    |> Ecto.Changeset.change(
      access_token_hash: hash(access),
      access_expires_at: DateTime.add(now, @access_seconds),
      refresh_token_hash: hash(refresh),
      refresh_expires_at: DateTime.add(now, @refresh_days, :day),
      last_used_at: now,
      updated_at: now
    )
    |> Ecto.Changeset.change(changes)
    |> Repo.insert_or_update!()

    {:ok,
     %{
       access_token: access,
       refresh_token: refresh,
       token_type: "Bearer",
       expires_in: @access_seconds,
       scope: Enum.join(grant.scopes, " ")
     }}
  end

  defp token(prefix),
    do: prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp hash(plain), do: :crypto.hash(:sha256, plain)

  defp now(opts), do: Keyword.get_lazy(opts, :now, fn -> DateTime.utc_now(:second) end)
end
