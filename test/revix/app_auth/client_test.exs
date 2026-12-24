defmodule Revix.AppAuth.ClientTest do
  use ExUnit.Case, async: true

  alias Revix.AppAuth.Client

  test "fetches a configured client" do
    assert Client.fetch("revix-ios") ==
             {:ok,
              %Client{
                id: "revix-ios",
                name: "Revix for iOS",
                redirect_uris: ["revix://oauth/callback"]
              }}
  end

  test "rejects an unknown client" do
    assert Client.fetch("revix-windows") == {:error, :invalid_client}
    assert Client.fetch(nil) == {:error, :invalid_client}
  end
end
