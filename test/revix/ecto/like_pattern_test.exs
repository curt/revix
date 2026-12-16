defmodule Revix.Ecto.LikePatternTest do
  use ExUnit.Case, async: true

  alias Revix.Ecto.LikePattern

  test "wraps text in wildcards, escaping LIKE's own" do
    assert LikePattern.contains(~S"50%_off\now") == ~S"%50\%\_off\\now%"
  end
end
