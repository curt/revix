defmodule RevixWeb.View.HelpersTest do
  use ExUnit.Case, async: true

  import RevixWeb.View.Helpers

  describe "format_date/1" do
    test "names the month in the current locale" do
      RevixWeb.Locale.put("en")
      assert format_date(~U[2026-12-09 22:00:00Z]) == "Dec 9, 2026"
      assert format_date(~N[2026-05-01 08:00:00]) == "May 1, 2026"

      RevixWeb.Locale.put("fr")
      assert format_date(~U[2026-12-09 22:00:00Z]) == "9 déc. 2026"
      assert format_date(~N[2026-05-01 08:00:00]) == "1 mai 2026"
    end

    test "explains its format string to translators" do
      pot = File.read!("priv/gettext/default.pot")

      assert pot =~
               ~r/#\. Calendar\.strftime\/3 format for a short date\.\n(#.*\n)*msgid "%b %-d, %Y"/
    end

    test "names every month" do
      dates = for month <- 1..12, do: Date.new!(2026, month, 1)

      RevixWeb.Locale.put("en")

      assert Enum.map(dates, &format_date/1) ==
               ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec) |> Enum.map(&"#{&1} 1, 2026")

      RevixWeb.Locale.put("fr")

      assert Enum.map(dates, &format_date/1) ==
               ~w(janv. févr. mars avr. mai juin juil. août sept. oct. nov. déc.)
               |> Enum.map(&"1 #{&1} 2026")
    end
  end

  describe "format_local_datetime/2" do
    test "formats time with standard time abbreviation" do
      assert format_local_datetime(~N[2026-01-15 10:30:00], "America/New_York") == "10:30 EST"
    end

    test "formats time with daylight saving time abbreviation" do
      assert format_local_datetime(~N[2026-07-15 10:30:00], "America/New_York") == "10:30 EDT"
    end

    test "formats time for UTC timezone" do
      assert format_local_datetime(~N[2026-03-10 14:00:00], "Etc/UTC") == "14:00 UTC"
    end

    test "formats time for non-US timezone" do
      assert format_local_datetime(~N[2026-01-15 09:00:00], "Europe/London") == "09:00 GMT"
    end

    test "formats time for non-US daylight saving timezone" do
      assert format_local_datetime(~N[2026-07-15 09:00:00], "Europe/London") == "09:00 BST"
    end

    test "formats midnight correctly" do
      assert format_local_datetime(~N[2026-01-15 00:00:00], "America/Denver") == "00:00 MST"
    end

    test "takes the earlier offset for a repeated wall time without a UTC hint" do
      # Europe/Paris falls back on 2026-10-25: 3:00 CEST -> 2:00 CET
      assert format_local_datetime(~N[2026-10-25 02:30:00], "Europe/Paris") == "02:30 CEST"
    end

    test "moves a skipped wall time forward" do
      # Europe/Paris springs forward on 2026-03-29: 2:00 CET -> 3:00 CEST
      assert format_local_datetime(~N[2026-03-29 02:30:00], "Europe/Paris") == "03:30 CEST"
    end
  end

  describe "format_local_datetime/3" do
    test "resolves ambiguous time to CEST with earlier UTC hint" do
      # UTC 00:30 corresponds to 02:30 CEST (before fall-back)
      assert format_local_datetime(
               ~N[2026-10-25 02:30:00],
               "Europe/Paris",
               ~U[2026-10-25 00:30:00Z]
             ) == "02:30 CEST"
    end

    test "resolves ambiguous time to CET with later UTC hint" do
      # UTC 01:30 corresponds to 02:30 CET (after fall-back)
      assert format_local_datetime(
               ~N[2026-10-25 02:30:00],
               "Europe/Paris",
               ~U[2026-10-25 01:30:00Z]
             ) == "02:30 CET"
    end

    test "works for unambiguous times with UTC hint" do
      assert format_local_datetime(
               ~N[2026-01-15 10:30:00],
               "America/New_York",
               ~U[2026-01-15 15:30:00Z]
             ) == "10:30 EST"
    end

    test "works for unambiguous DST times with UTC hint" do
      assert format_local_datetime(
               ~N[2026-07-15 10:30:00],
               "America/New_York",
               ~U[2026-07-15 14:30:00Z]
             ) == "10:30 EDT"
    end
  end

  describe "format_local_date/2" do
    test "gives the date in the given zone, not UTC" do
      assert format_local_date(~U[2026-05-27 03:00:00Z], "America/Denver") == "2026-05-26"
    end

    test "gives the date ahead of UTC in an eastern zone" do
      assert format_local_date(~U[2026-05-26 20:00:00Z], "Asia/Tokyo") == "2026-05-27"
    end

    test "keeps the UTC date when there is no zone" do
      assert format_local_date(~U[2026-05-27 03:00:00Z], nil) == "2026-05-27"
    end
  end
end
