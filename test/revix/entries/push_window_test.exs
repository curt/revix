defmodule Revix.Entries.PushWindowTest do
  use ExUnit.Case, async: true

  alias Revix.Entries.Entry
  alias Revix.Entries.PushWindow

  @now ~U[2026-12-20 12:00:00Z]

  defp published_days_ago(days, seconds \\ 0),
    do: %Entry{published_at_utc: DateTime.add(@now, -(days * 86_400 + seconds), :second)}

  describe "open?/2" do
    test "a draft is open" do
      assert PushWindow.open?(%Entry{published_at_utc: nil}, now: @now, max_age_days: 30)
    end

    test "an entry published within the window is open" do
      assert PushWindow.open?(published_days_ago(29), now: @now, max_age_days: 30)
    end

    test "an entry published exactly max_age_days ago is open" do
      assert PushWindow.open?(published_days_ago(30), now: @now, max_age_days: 30)
    end

    test "an entry published a second past the window is closed" do
      refute PushWindow.open?(published_days_ago(30, 1), now: @now, max_age_days: 30)
    end

    test "max_age_days sets the window" do
      refute PushWindow.open?(published_days_ago(6), now: @now, max_age_days: 5)
      assert PushWindow.open?(published_days_ago(6), now: @now, max_age_days: 7)
    end

    test "defaults to the configured window and the current time" do
      days = Application.fetch_env!(:revix, :federation)[:update_push_max_age_days]
      now = DateTime.utc_now(:second)

      assert PushWindow.open?(%Entry{published_at_utc: DateTime.add(now, -days * 86_400 + 60)})
      refute PushWindow.open?(%Entry{published_at_utc: DateTime.add(now, -days * 86_400 - 60)})
    end
  end
end
