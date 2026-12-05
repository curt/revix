defmodule Revix.Ecto.BlockKindTest do
  use ExUnit.Case, async: true

  alias Revix.Ecto.BlockKind

  @kinds [user: "user", domain: "domain"]

  test "type/0 is a string" do
    assert BlockKind.type() == :string
  end

  test "cast/1 accepts each kind as an atom or a string" do
    for {atom, string} <- @kinds do
      assert BlockKind.cast(atom) == {:ok, atom}
      assert BlockKind.cast(string) == {:ok, atom}
    end
  end

  test "cast/1 rejects anything else" do
    assert BlockKind.cast(:server) == :error
    assert BlockKind.cast("server") == :error
    assert BlockKind.cast(nil) == :error
  end

  test "load/1 loads each kind and rejects anything else" do
    for {atom, string} <- @kinds, do: assert(BlockKind.load(string) == {:ok, atom})
    assert BlockKind.load("server") == :error
  end

  test "dump/1 dumps each kind and rejects anything else" do
    for {atom, string} <- @kinds, do: assert(BlockKind.dump(atom) == {:ok, string})
    assert BlockKind.dump(:server) == :error
  end

  test "values/0 lists the kinds" do
    assert BlockKind.values() == [:user, :domain]
  end
end
