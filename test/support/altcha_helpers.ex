defmodule RevixWeb.AltchaHelpers do
  @moduledoc "Solves ALTCHA challenges in tests, as the signup widget would."

  alias RevixWeb.Altcha

  @doc "A submittable payload for a fresh challenge; `opts` go to `Altcha.challenge/1`."
  def solved_payload(opts \\ []), do: opts |> Altcha.challenge() |> solve()

  @doc "Encodes `challenge` solved with `number` (default: the right one)."
  def solve(challenge, number \\ nil) do
    %{
      algorithm: challenge.algorithm,
      challenge: challenge.challenge,
      number: number || find_number(challenge),
      salt: challenge.salt,
      signature: challenge.signature
    }
    |> Jason.encode!()
    |> Base.encode64()
  end

  defp find_number(%{challenge: target, salt: salt, maxnumber: max}) do
    Enum.find(0..max, fn n -> sha256(salt <> Integer.to_string(n)) == target end) ||
      raise "no solution up to #{max}"
  end

  defp sha256(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
end
