defmodule Revix.Ecto.Base58IdTest do
  use ExUnit.Case, async: true

  alias Revix.Ecto.Base58Id

  # 2^64 - 1, and the next string up.
  @largest "jpXCZedGfVQ"
  @oversized "jpXCZedGfVR"

  test "is stored as a string" do
    assert Base58Id.type() == :string
  end

  test "casts and dumps 64-bit ids unchanged" do
    for id <- ["11111111111", @largest] do
      assert Base58Id.cast(id) == {:ok, id}
      assert Base58Id.dump(id) == {:ok, id}
    end
  end

  test "refuses malformed ids and ids above 64 bits" do
    for value <- [@oversized, "zzzzzzzzzzz", "1111111111", "111111111111", "0OIl1111111", 1, nil] do
      assert Base58Id.cast(value) == :error
      assert Base58Id.dump(value) == :error
    end
  end

  test "loads any stored string, in columns and embeds" do
    assert Base58Id.load(@oversized) == {:ok, @oversized}
    assert Base58Id.load(nil) == :error
    assert Ecto.Type.embedded_load(Base58Id, @oversized, :json) == {:ok, @oversized}
  end

  test "autogenerates distinct ids" do
    ids = for _ <- 1..100, do: Base58Id.autogenerate()
    assert Enum.all?(ids, &(Base58Id.cast(&1) == {:ok, &1}))
    assert ids == Enum.uniq(ids)
  end
end
