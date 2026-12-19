defmodule RevixWeb.Altcha do
  @moduledoc """
  Issues and verifies ALTCHA proof-of-work challenges for the signup form.

  A challenge asks the browser to find the number whose SHA-256 with the salt
  gives `challenge`; the HMAC `signature`, keyed from the endpoint's
  `secret_key_base`, proves we issued it. The salt carries `issued` (ms) and
  `expires` (s) times, so a tampered expiry breaks the hash. Each solution is
  accepted once (`Revix.RateLimiter.claim/3`), and not sooner than
  `:min_age_ms` after issue, which doubles as a minimum time to fill the form.

  Options: `:now` (ms), `:max_number`, `:min_age_ms` (defaults from
  `config :revix, RevixWeb.Altcha`) and `:table` for the claim store.
  """

  alias Plug.Crypto.KeyGenerator
  alias Revix.RateLimiter

  @algorithm "SHA-256"
  @ttl_seconds 20 * 60

  @doc "A fresh challenge, shaped for the widget's `challengejson` attribute."
  def challenge(opts \\ []) do
    now = now(opts)
    max = setting(opts, :max_number)
    params = URI.encode_query(issued: now, expires: div(now, 1000) + @ttl_seconds)
    salt = Base.encode16(:crypto.strong_rand_bytes(12), case: :lower) <> "?" <> params
    challenge = sha256(salt <> Integer.to_string(Enum.random(0..max)))

    %{
      algorithm: @algorithm,
      challenge: challenge,
      maxnumber: max,
      salt: salt,
      signature: sign(challenge)
    }
  end

  @doc """
  Checks the base64 JSON payload the widget submits. Returns `:ok` or
  `{:error, :invalid | :expired | :too_fast | :used}`.
  """
  def verify(payload, opts \\ []) do
    now = now(opts)

    with {:ok, solution} <- decode(payload),
         :ok <- check_solution(solution),
         {:ok, issued, expires_ms} <- salt_times(solution.salt),
         :ok <- check_expiry(expires_ms, now),
         :ok <- check_age(now - issued, setting(opts, :min_age_ms)) do
      RateLimiter.claim({:altcha, solution.signature}, expires_ms - now, opts)
    end
  end

  defp decode(payload) when is_binary(payload) do
    with {:ok, json} <- Base.decode64(payload),
         {:ok, map} <- Jason.decode(json) do
      solution(map)
    else
      _ -> {:error, :invalid}
    end
  end

  defp decode(_payload), do: {:error, :invalid}

  defp solution(%{
         "algorithm" => @algorithm,
         "challenge" => challenge,
         "number" => number,
         "salt" => salt,
         "signature" => signature
       })
       when is_binary(challenge) and is_integer(number) and is_binary(salt) and
              is_binary(signature) do
    {:ok, %{challenge: challenge, number: number, salt: salt, signature: signature}}
  end

  defp solution(_map), do: {:error, :invalid}

  defp check_solution(%{challenge: challenge, number: number, salt: salt, signature: signature}) do
    solved? = Plug.Crypto.secure_compare(sha256(salt <> Integer.to_string(number)), challenge)
    signed? = Plug.Crypto.secure_compare(sign(challenge), signature)
    ok_if(solved? and signed?, :invalid)
  end

  defp salt_times(salt) do
    with [_random, query] <- String.split(salt, "?", parts: 2),
         %{"issued" => issued, "expires" => expires} <- URI.decode_query(query),
         {issued, ""} <- Integer.parse(issued),
         {expires, ""} <- Integer.parse(expires) do
      {:ok, issued, expires * 1000}
    else
      _ -> {:error, :invalid}
    end
  end

  defp check_expiry(expires_ms, now), do: ok_if(now < expires_ms, :expired)
  defp check_age(age_ms, min_age_ms), do: ok_if(age_ms >= min_age_ms, :too_fast)

  defp ok_if(true, _reason), do: :ok
  defp ok_if(false, reason), do: {:error, reason}

  defp sha256(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp sign(challenge),
    do: :crypto.mac(:hmac, :sha256, key(), challenge) |> Base.encode16(case: :lower)

  defp key do
    RevixWeb.Endpoint.config(:secret_key_base)
    |> KeyGenerator.generate("altcha", cache: Plug.Crypto.Keys)
  end

  defp setting(opts, name),
    do: Keyword.get_lazy(opts, name, fn -> Application.fetch_env!(:revix, __MODULE__)[name] end)

  defp now(opts), do: Keyword.get_lazy(opts, :now, fn -> System.system_time(:millisecond) end)
end
