defmodule RevixWeb.EntryHistoryComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias RevixWeb.EntryHistoryComponents

  test "local_time shows UTC without a zone and the local time with one" do
    utc = ~U[2026-12-10 19:50:30Z]

    assert render_component(&EntryHistoryComponents.local_time/1, utc: utc, tz: nil) =~
             ">2026-12-10 19:50 UTC</time>"

    assert render_component(&EntryHistoryComponents.local_time/1, utc: utc, tz: "Asia/Tokyo") =~
             ">2026-12-11 04:50 JST</time>"
  end
end
