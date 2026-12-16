defmodule Revix.Ecto.EnumTest do
  use ExUnit.Case, async: true

  defmodule Fruit do
    use Revix.Ecto.Enum, values: [:apple, :pear]
  end

  defmodule Colour do
    use Revix.Ecto.Enum, values: [:red, :blue], cast_strings: true
  end

  test "stores as a string" do
    assert Fruit.type() == :string
  end

  test "lists its values in order" do
    assert Fruit.values() == [:apple, :pear]
  end

  test "casts its atoms only" do
    assert Fruit.cast(:pear) == {:ok, :pear}
    assert Fruit.cast("pear") == :error
    assert Fruit.cast(:plum) == :error
  end

  test "casts names too with cast_strings" do
    assert Colour.cast("blue") == {:ok, :blue}
    assert Colour.cast(:red) == {:ok, :red}
    assert Colour.cast("green") == :error
  end

  test "loads and dumps names" do
    assert Fruit.load("apple") == {:ok, :apple}
    assert Fruit.load("plum") == :error
    assert Fruit.dump(:apple) == {:ok, "apple"}
    assert Fruit.dump("apple") == :error
  end
end
