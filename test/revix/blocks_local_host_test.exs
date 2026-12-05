defmodule Revix.BlocksLocalHostTest do
  # Swaps the URLs module, which is global, so it can't run async.
  use Revix.DataCase, async: false

  alias Revix.Blocks

  defmodule SubdomainURLs do
    def local_host, do: "revix.Example.com"
  end

  setup do
    original = Application.get_env(:revix, :urls)
    Application.put_env(:revix, :urls, SubdomainURLs)
    on_exit(fn -> Application.put_env(:revix, :urls, original) end)
  end

  test "refuses a block on a parent domain of this site" do
    assert {:error, changeset} =
             Blocks.create_block(%{"kind" => "domain", "value" => "example.com"})

    assert %{value: ["would block this site"]} = errors_on(changeset)
  end

  test "allows a sibling subdomain" do
    assert {:ok, _} = Blocks.create_block(%{"kind" => "domain", "value" => "other.example.com"})
  end

  test "allows a domain that only ends with the same letters" do
    assert {:ok, _} = Blocks.create_block(%{"kind" => "domain", "value" => "ample.com"})
  end
end
