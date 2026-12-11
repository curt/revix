defmodule Revix.Ecto.VisibilityTest do
  use ExUnit.Case, async: true

  alias Revix.Ecto.Visibility

  describe "cast/1" do
    test "casts valid atoms" do
      for value <- [:public, :instance, :followers, :private] do
        assert Visibility.cast(value) == {:ok, value}
      end
    end

    test "casts valid strings" do
      assert Visibility.cast("public") == {:ok, :public}
      assert Visibility.cast("instance") == {:ok, :instance}
      assert Visibility.cast("followers") == {:ok, :followers}
      assert Visibility.cast("private") == {:ok, :private}
    end

    test "rejects invalid values" do
      assert Visibility.cast(:everyone) == :error
      assert Visibility.cast("public ") == :error
      assert Visibility.cast(nil) == :error
    end
  end

  describe "load/1" do
    test "loads valid strings" do
      assert Visibility.load("public") == {:ok, :public}
      assert Visibility.load("instance") == {:ok, :instance}
      assert Visibility.load("followers") == {:ok, :followers}
      assert Visibility.load("private") == {:ok, :private}
    end

    test "rejects invalid strings" do
      assert Visibility.load("everyone") == :error
      assert Visibility.load("") == :error
    end
  end

  describe "dump/1" do
    test "dumps valid atoms" do
      assert Visibility.dump(:public) == {:ok, "public"}
      assert Visibility.dump(:instance) == {:ok, "instance"}
      assert Visibility.dump(:followers) == {:ok, "followers"}
      assert Visibility.dump(:private) == {:ok, "private"}
    end

    test "rejects invalid values" do
      assert Visibility.dump("public") == :error
      assert Visibility.dump(nil) == :error
    end
  end

  test "values/0 lists all visibilities" do
    assert Visibility.values() == [:private, :followers, :instance, :public]
  end
end
