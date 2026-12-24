defmodule Revix.People.PersonToken do
  @moduledoc """
  Session, magic-link, and email-change tokens, and the queries that verify
  them.
  """

  use Revix.Schema
  import Ecto.Query
  alias Revix.People.PersonToken

  @hash_algorithm :sha256
  @rand_size 32

  # It is very important to keep the magic link token expiry short,
  # since someone with access to the email may take over the account.
  @magic_link_validity_in_minutes 15
  @change_email_validity_in_days 7
  @session_validity_in_days 14

  schema "people_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    field :authenticated_at, :utc_datetime
    field :code_hash, :binary, redact: true
    belongs_to :person, Revix.People.Person

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix's default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual person
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.
  """
  def build_session_token(person) do
    token = :crypto.strong_rand_bytes(@rand_size)
    dt = person.authenticated_at || DateTime.utc_now(:second)

    {token,
     %PersonToken{token: token, context: "session", person_id: person.id, authenticated_at: dt}}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the person found by the token, if any, along with the token's creation time.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days).
  """
  def verify_session_token_query(token) do
    query =
      from token in by_token_and_context_query(token, "session"),
        join: person in assoc(token, :person),
        where: token.inserted_at > ago(@session_validity_in_days, "day"),
        select: {%{person | authenticated_at: token.authenticated_at}, token.inserted_at}

    {:ok, query}
  end

  @doc """
  Builds a token and its hash to be delivered to the person's email.

  The non-hashed token is sent to the person email while the
  hashed part is stored in the database. The original token cannot be reconstructed,
  which means anyone with read-only access to the database cannot directly use
  the token in the application to gain access. Furthermore, if the person changes
  their email in the system, the tokens sent to the previous email are no longer
  valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(person, context) do
    build_hashed_token(person, context, person.email)
  end

  @doc """
  Builds a login token that also carries a six-digit sign-in code, for
  signing in where the link can't be opened, such as an app's sign-in
  sheet. Returns `{encoded_token, code, person_token}`; only hashes are
  stored, and using either the link or the code deletes the token.
  """
  def build_login_token(person) do
    {encoded_token, person_token} = build_email_token(person, "login")

    code = random_code()

    {encoded_token, code, %{person_token | code_hash: hash_code(person, code)}}
  end

  @doc """
  The lookup query for `person`'s login token with sign-in `code`: valid for
  as long as the link, and only while the email it went to is the person's.
  Returns `{person, token}`.
  """
  def verify_login_code_query(person, code) do
    from token in by_code_query(hash_code(person, code)),
      join: person in assoc(token, :person),
      where: token.person_id == ^person.id,
      where: token.inserted_at > ago(^@magic_link_validity_in_minutes, "minute"),
      where: token.sent_to == person.email,
      limit: 1,
      select: {person, token}
  end

  defp by_code_query(code_hash),
    do: from(PersonToken, where: [code_hash: ^code_hash, context: "login"])

  # The modulo bias is under one in four thousand, too small to help guessing.
  defp random_code do
    <<n::32>> = :crypto.strong_rand_bytes(4)
    n |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0")
  end

  defp hash_code(person, code), do: :crypto.hash(@hash_algorithm, person.id <> ":" <> code)

  defp build_hashed_token(person, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %PersonToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       person_id: person.id
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  If found, the query returns a tuple of the form `{person, token}`.

  The given token is valid if it matches its hashed counterpart in the
  database. This function also checks if the token is being used within
  15 minutes. The context of a magic link token is always "login".
  """
  def verify_magic_link_token_query(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, "login"),
            join: person in assoc(token, :person),
            where: token.inserted_at > ago(^@magic_link_validity_in_minutes, "minute"),
            where: token.sent_to == person.email,
            select: {person, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the person_token found by the token, if any.

  This is used to validate requests to change the person
  email.
  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def verify_change_email_token_query(token, "change:" <> _ = context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            where: token.inserted_at > ago(@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  defp by_token_and_context_query(token, context) do
    from PersonToken, where: [token: ^token, context: ^context]
  end
end
