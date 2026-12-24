defmodule Revix.Likes.LikeTest do
  use ExUnit.Case, async: true

  alias Revix.Likes.Like

  describe "active?/1" do
    test "returns true when unliked_at is nil" do
      assert Like.active?(%Like{unliked_at: nil})
    end

    test "returns false when unliked_at is set" do
      refute Like.active?(%Like{unliked_at: ~U[2024-01-01 00:00:00Z]})
    end
  end

  describe "unlike_changeset/1" do
    test "sets unliked_at to a recent UTC datetime" do
      like = %Like{unliked_at: nil}
      cs = Like.unlike_changeset(like)
      assert cs.valid?
      unliked_at = Ecto.Changeset.get_change(cs, :unliked_at)
      assert %DateTime{} = unliked_at
      assert DateTime.diff(DateTime.utc_now(), unliked_at) < 5
    end
  end
end
