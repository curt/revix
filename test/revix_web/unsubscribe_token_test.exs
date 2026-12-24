defmodule RevixWeb.UnsubscribeTokenTest do
  use ExUnit.Case, async: true

  alias RevixWeb.UnsubscribeToken

  @salt "digest unsubscribe"

  defp signed(payload, opts \\ []),
    do: Phoenix.Token.sign(RevixWeb.Endpoint, @salt, payload, opts)

  test "carries the email kind and person id" do
    token = UnsubscribeToken.sign(:digest, "abcdefghijk")
    assert UnsubscribeToken.verify(token) == {:ok, {:digest, "abcdefghijk"}}
  end

  test "signs the kind by name, so tokens don't depend on atoms" do
    token = UnsubscribeToken.sign(:digest, "abcdefghijk")

    assert Phoenix.Token.verify(RevixWeb.Endpoint, @salt, token, max_age: :infinity) ==
             {:ok, {"digest", "abcdefghijk"}}
  end

  test "reads a token holding only a person id, from earlier emails, as a digest's" do
    assert UnsubscribeToken.verify(signed("abcdefghijk")) == {:ok, {:digest, "abcdefghijk"}}
  end

  test "never expires" do
    token = signed({"digest", "abcdefghijk"}, signed_at: 0)
    assert UnsubscribeToken.verify(token) == {:ok, {:digest, "abcdefghijk"}}
  end

  test "rejects an unknown kind" do
    assert UnsubscribeToken.verify(signed({"newsletter", "abcdefghijk"})) == {:error, :invalid}
  end

  test "rejects a token it didn't sign" do
    assert UnsubscribeToken.verify("nope") == {:error, :invalid}

    other = Phoenix.Token.sign(RevixWeb.Endpoint, "other purpose", {"digest", "abcdefghijk"})
    assert UnsubscribeToken.verify(other) == {:error, :invalid}
  end
end
