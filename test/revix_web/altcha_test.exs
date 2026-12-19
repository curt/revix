defmodule RevixWeb.AltchaTest do
  use ExUnit.Case, async: true

  import RevixWeb.AltchaHelpers

  alias RevixWeb.Altcha

  @now 1_800_000_000_000

  defp encode(map), do: map |> Jason.encode!() |> Base.encode64()
  defp decode(payload), do: payload |> Base.decode64!() |> Jason.decode!()
  defp verify(payload, opts \\ []), do: Altcha.verify(payload, [now: @now + 5_000] ++ opts)

  describe "challenge/1" do
    test "issues a signed SHA-256 challenge whose salt carries its issue and expiry times" do
      c = Altcha.challenge(now: @now, max_number: 50)

      assert c.algorithm == "SHA-256"
      assert c.maxnumber == 50
      assert c.challenge =~ ~r/\A[0-9a-f]{64}\z/
      assert c.signature =~ ~r/\A[0-9a-f]{64}\z/
      assert [_random, query] = String.split(c.salt, "?")

      assert URI.decode_query(query) == %{
               "expires" => Integer.to_string(div(@now, 1000) + 20 * 60),
               "issued" => Integer.to_string(@now)
             }

      refute Altcha.challenge(now: @now).salt == c.salt
    end

    test "uses the configured maximum number by default" do
      assert Altcha.challenge().maxnumber ==
               Application.fetch_env!(:revix, Altcha)[:max_number]
    end
  end

  describe "verify/2" do
    test "accepts a solved challenge once" do
      payload = solved_payload(now: @now)

      assert verify(payload) == :ok
      assert verify(payload) == {:error, :used}
    end

    test "remembers a used solution until its challenge expires" do
      payload = solved_payload(now: @now)
      expires_ms = (div(@now, 1000) + 20 * 60) * 1000

      assert verify(payload) == :ok
      Revix.RateLimiter.sweep(now: expires_ms - 1)
      assert Altcha.verify(payload, now: expires_ms - 1) == {:error, :used}
    end

    test "rejects anything that isn't a well-formed payload" do
      assert verify(nil) == {:error, :invalid}
      assert verify("") == {:error, :invalid}
      assert verify("not base64!") == {:error, :invalid}
      assert verify(Base.encode64("not json")) == {:error, :invalid}
      assert verify(encode(%{"algorithm" => "SHA-256"})) == {:error, :invalid}
      assert verify(encode(["a list"])) == {:error, :invalid}

      for number <- ["1", 1.5] do
        bad_number =
          solved_payload(now: @now) |> decode() |> Map.put("number", number) |> encode()

        assert verify(bad_number) == {:error, :invalid}
      end
    end

    test "rejects a wrong number" do
      c = Altcha.challenge(now: @now, max_number: 50)
      right = c |> solve() |> decode() |> Map.fetch!("number")

      assert verify(solve(c, right + 1)) == {:error, :invalid}
    end

    test "rejects another algorithm" do
      payload = solved_payload(now: @now) |> decode() |> Map.put("algorithm", "SHA-1") |> encode()
      assert verify(payload) == {:error, :invalid}
    end

    test "rejects a forged signature or a salt edited to extend the expiry" do
      map = solved_payload(now: @now) |> decode()

      assert verify(encode(%{map | "signature" => String.duplicate("0", 64)})) ==
               {:error, :invalid}

      later = String.replace(map["salt"], ~r/expires=\d+/, "expires=9999999999")
      assert verify(encode(%{map | "salt" => later})) == {:error, :invalid}
    end

    test "rejects a challenge signed with another key" do
      c = Altcha.challenge(now: @now, max_number: 50)

      forged = %{
        c
        | signature:
            :crypto.mac(:hmac, :sha256, "other key", c.challenge) |> Base.encode16(case: :lower)
      }

      assert verify(solve(forged)) == {:error, :invalid}
    end

    test "rejects an expired challenge" do
      payload = solved_payload(now: @now)
      expires_ms = (div(@now, 1000) + 20 * 60) * 1000

      assert Altcha.verify(payload, now: expires_ms) == {:error, :expired}
      assert Altcha.verify(payload, now: expires_ms - 1) == :ok
    end

    test "rejects a form submitted faster than the minimum fill time" do
      payload = solved_payload(now: @now)

      assert Altcha.verify(payload, now: @now + 1_999, min_age_ms: 2_000) ==
               {:error, :too_fast}

      assert Altcha.verify(payload, now: @now + 2_000, min_age_ms: 2_000) == :ok
    end

    test "uses the configured minimum fill time by default" do
      payload = solved_payload(now: @now)
      assert Application.fetch_env!(:revix, Altcha)[:min_age_ms] == 0
      assert Altcha.verify(payload, now: @now) == :ok
    end
  end
end
