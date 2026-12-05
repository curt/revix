defmodule Revix.BlocksTest do
  use Revix.DataCase, async: true

  alias Revix.Blocks
  alias Revix.Blocks.Block

  defp block!(kind, value) do
    {:ok, block} = Blocks.create_block(%{"kind" => kind, "value" => value})
    block
  end

  describe "create_block/2" do
    test "stores a user block with its exact URI" do
      assert {:ok, %Block{kind: :user, value: "https://remote.example/users/bob"}} =
               Blocks.create_block(%{
                 "kind" => "user",
                 "value" => "https://remote.example/users/bob"
               })
    end

    test "trims whitespace around a user URI" do
      assert {:ok, %Block{value: "https://remote.example/users/bob"}} =
               Blocks.create_block(%{
                 "kind" => "user",
                 "value" => "  https://remote.example/users/bob \n"
               })
    end

    test "normalizes a user URI's scheme and host case and drops a key fragment" do
      assert {:ok, %Block{value: "https://remote.example/users/Bob"}} =
               Blocks.create_block(%{
                 "kind" => "user",
                 "value" => "HTTPS://Remote.Example./users/Bob#main-key"
               })
    end

    test "rejects a user value that is not an http(s) URI" do
      assert {:error, changeset} = Blocks.create_block(%{"kind" => "user", "value" => "bob"})
      assert %{value: ["must be an http or https URI"]} = errors_on(changeset)

      assert {:error, changeset} =
               Blocks.create_block(%{"kind" => "user", "value" => "ftp://remote.example/bob"})

      assert %{value: ["must be an http or https URI"]} = errors_on(changeset)
    end

    test "reduces a domain value to its lowercased host" do
      assert {:ok, %Block{kind: :domain, value: "social.example.com"}} =
               Blocks.create_block(%{
                 "kind" => "domain",
                 "value" => "https://Social.Example.COM:8443/users/bob"
               })

      assert {:ok, %Block{value: "other.example"}} =
               Blocks.create_block(%{"kind" => "domain", "value" => " Other.Example. "})
    end

    test "rejects a domain that is a public suffix" do
      assert {:error, changeset} = Blocks.create_block(%{"kind" => "domain", "value" => "co.uk"})
      assert %{value: ["is a public suffix and can't be blocked"]} = errors_on(changeset)

      assert {:error, changeset} = Blocks.create_block(%{"kind" => "domain", "value" => "com"})
      assert %{value: ["is a public suffix and can't be blocked"]} = errors_on(changeset)
    end

    test "rejects a domain value that is not a host name" do
      assert {:error, changeset} =
               Blocks.create_block(%{"kind" => "domain", "value" => "not a host"})

      assert %{value: ["must be a domain name"]} = errors_on(changeset)
    end

    test "refuses a domain block that covers this site" do
      # The test endpoint's host is localhost.
      assert {:error, changeset} =
               Blocks.create_block(%{"kind" => "domain", "value" => "localhost"})

      assert %{value: ["would block this site"]} = errors_on(changeset)
    end

    test "refuses a user block on a person here" do
      assert {:error, changeset} =
               Blocks.create_block(%{
                 "kind" => "user",
                 "value" => "http://localhost:4000/people/x"
               })

      assert %{value: ["is a person on this site"]} = errors_on(changeset)
    end

    test "requires kind and value" do
      assert {:error, changeset} = Blocks.create_block(%{})
      assert %{kind: ["can't be blank"], value: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects an unknown kind" do
      assert {:error, changeset} =
               Blocks.create_block(%{"kind" => "server", "value" => "remote.example"})

      assert %{kind: ["is invalid"]} = errors_on(changeset)
    end

    test "rejects a duplicate block" do
      block!("domain", "remote.example")

      assert {:error, changeset} =
               Blocks.create_block(%{"kind" => "domain", "value" => "REMOTE.example"})

      assert %{value: ["is already blocked"]} = errors_on(changeset)
    end

    test "ignores fields other than kind and value" do
      purged_at = ~U[2026-01-01 00:00:00Z]

      assert {:ok, %Block{purged_at: nil}} =
               Blocks.create_block(%{
                 "kind" => "domain",
                 "value" => "remote.example",
                 "purged_at" => purged_at
               })
    end

    test "does not enqueue a purge by default" do
      block = block!("domain", "remote.example")
      refute_enqueued(worker: Revix.Workers.PurgeBlockedWorker, args: %{block_id: block.id})
    end

    test "enqueues a purge when asked" do
      {:ok, block} =
        Blocks.create_block(%{"kind" => "domain", "value" => "remote.example"}, purge: true)

      assert_enqueued(worker: Revix.Workers.PurgeBlockedWorker, args: %{block_id: block.id})
    end

    test "does not enqueue a purge for an invalid block" do
      {:error, _} = Blocks.create_block(%{"kind" => "domain", "value" => "com"}, purge: true)
      refute_enqueued(worker: Revix.Workers.PurgeBlockedWorker)
    end
  end

  describe "list_blocks/0" do
    test "returns blocks newest first" do
      older = block!("domain", "older.example")

      Repo.update_all(from(b in Block, where: b.id == ^older.id),
        set: [inserted_at: ~U[2026-01-01 00:00:00Z]]
      )

      newer = block!("user", "https://newer.example/users/a")

      assert [%Block{id: first}, %Block{id: second}] = Blocks.list_blocks()
      assert {first, second} == {newer.id, older.id}
    end

    test "returns an empty list when nothing is blocked" do
      assert Blocks.list_blocks() == []
    end
  end

  describe "get_block/1 and delete_block/1" do
    test "deletes a block" do
      block = block!("domain", "remote.example")
      assert {:ok, %Block{}} = Blocks.delete_block(block)
      assert Blocks.get_block(block.id) == nil
      refute Blocks.blocked?("https://remote.example/users/bob")
    end

    test "get_block returns the block" do
      block = block!("domain", "remote.example")
      assert %Block{id: id} = Blocks.get_block(block.id)
      assert id == block.id
    end
  end

  describe "blocked?/1" do
    test "a user block matches only its exact URI" do
      block!("user", "https://remote.example/users/bob")

      assert Blocks.blocked?("https://remote.example/users/bob")
      refute Blocks.blocked?("https://remote.example/users/alice")
      refute Blocks.blocked?("https://remote.example/users/bob/followers")
    end

    test "a domain block matches its host and subdomains" do
      block!("domain", "example.com")

      assert Blocks.blocked?("https://example.com/users/bob")
      assert Blocks.blocked?("https://social.example.com/users/bob")
      assert Blocks.blocked?("https://a.b.EXAMPLE.com:8443/users/bob")
    end

    test "a domain block matches a host written with a trailing dot" do
      block!("domain", "example.com")

      assert Blocks.blocked?("https://example.com./users/bob")
      assert Blocks.blocked?("https://social.example.com./users/bob")
    end

    test "a user block matches regardless of host case, trailing dot or fragment" do
      block!("user", "https://remote.example/users/bob")

      assert Blocks.blocked?("https://REMOTE.example/users/bob")
      assert Blocks.blocked?("https://remote.example./users/bob")
      assert Blocks.blocked?("https://remote.example/users/bob#main-key")
      refute Blocks.blocked?("https://remote.example/users/BOB")
    end

    test "a domain block does not match a different host that ends the same way" do
      block!("domain", "example.com")

      refute Blocks.blocked?("https://notexample.com/users/bob")
      refute Blocks.blocked?("https://example.com.evil.test/users/bob")
    end

    test "a subdomain block does not match its parent domain" do
      block!("domain", "social.example.com")

      refute Blocks.blocked?("https://example.com/users/bob")
      refute Blocks.blocked?("https://other.example.com/users/bob")
    end

    test "is false for nil, non-strings and unparseable values" do
      block!("domain", "example.com")

      refute Blocks.blocked?(nil)
      refute Blocks.blocked?(42)
      refute Blocks.blocked?("not a uri")
      refute Blocks.blocked?("")
    end

    test "is false when nothing is blocked" do
      refute Blocks.blocked?("https://example.com/users/bob")
    end
  end

  describe "any_blocked?/1" do
    test "is true when any URI is blocked" do
      block!("domain", "example.com")

      assert Blocks.any_blocked?([nil, "https://ok.test/a", "https://example.com/b"])
      refute Blocks.any_blocked?([nil, "https://ok.test/a"])
      refute Blocks.any_blocked?([])
    end
  end

  describe "covering_block/1" do
    test "returns the block that matches a URI" do
      user = block!("user", "https://remote.example/users/bob")
      domain = block!("domain", "example.com")

      assert %Block{id: user_id} = Blocks.covering_block("https://Remote.example/users/bob")
      assert user_id == user.id
      assert %Block{id: domain_id} = Blocks.covering_block("https://a.example.com/users/x")
      assert domain_id == domain.id
    end

    test "is nil when nothing matches, or for a value that isn't a URI" do
      block!("domain", "example.com")

      assert Blocks.covering_block("https://other.test/users/bob") == nil
      assert Blocks.covering_block("not a uri") == nil
      assert Blocks.covering_block(nil) == nil
    end
  end

  describe "blocked_among/1" do
    test "returns the URIs a block matches, as a set" do
      block!("domain", "example.com")
      block!("user", "https://remote.example/users/bob")

      assert Blocks.blocked_among([
               "https://a.example.com/users/x",
               "https://remote.example/users/bob",
               "https://remote.example/users/alice",
               nil
             ]) ==
               MapSet.new(["https://a.example.com/users/x", "https://remote.example/users/bob"])
    end

    test "is empty when nothing is blocked" do
      assert Blocks.blocked_among(["https://a.example.com/users/x"]) == MapSet.new()
    end
  end

  describe "matches?/2" do
    test "matches users exactly and domains by host suffix" do
      user = %Block{kind: :user, value: "https://remote.example/users/bob"}
      domain = %Block{kind: :domain, value: "example.com"}

      assert Blocks.matches?(user, "https://remote.example/users/bob")
      refute Blocks.matches?(user, "https://remote.example/users/bobby")
      refute Blocks.matches?(user, nil)
      assert Blocks.matches?(domain, "https://example.com/x")
      assert Blocks.matches?(domain, "https://a.example.com/x")
      refute Blocks.matches?(domain, "https://notexample.com/x")
      refute Blocks.matches?(domain, "not a uri")
      refute Blocks.matches?(domain, nil)
      assert Blocks.matches?(domain, "https://a.example.com./x")
      assert Blocks.matches?(user, "https://Remote.example/users/bob#key")
    end
  end

  describe "domain_options/1" do
    test "lists hosts from the full host down to the registrable domain" do
      assert Blocks.domain_options("https://a.revix.example.com/users/bob") ==
               ["a.revix.example.com", "revix.example.com", "example.com"]
    end

    test "stops at the registrable domain under a multi-label public suffix" do
      assert Blocks.domain_options("https://revix.example.co.uk/users/bob") ==
               ["revix.example.co.uk", "example.co.uk"]
    end

    test "offers just the host when it is the registrable domain" do
      assert Blocks.domain_options("https://example.com/users/bob") == ["example.com"]
    end

    test "lowercases the host" do
      assert Blocks.domain_options("https://Revix.Example.com/users/bob") ==
               ["revix.example.com", "example.com"]
    end

    test "offers the bare host when it has no public suffix" do
      assert Blocks.domain_options("http://localhost:4000/users/bob") == ["localhost"]
    end

    test "returns an empty list for a value with no host" do
      assert Blocks.domain_options("not a uri") == []
      assert Blocks.domain_options(nil) == []
    end
  end
end
