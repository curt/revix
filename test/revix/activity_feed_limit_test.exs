defmodule Revix.ActivityFeedLimitTest do
  # Changes app config other tests read.
  use ExUnit.Case, async: false

  alias Revix.ActivityFeed

  setup do
    on_exit(fn -> Application.put_env(:revix, :home, activity_limit: 50) end)
  end

  test "reads the configured limit" do
    Application.put_env(:revix, :home, activity_limit: 7)
    assert ActivityFeed.activity_limit() == 7
  end

  test "defaults to 50" do
    Application.put_env(:revix, :home, [])
    assert ActivityFeed.activity_limit() == 50
  end
end
