defmodule Revix.Mailer.UnsubscribeTest do
  use ExUnit.Case, async: true

  alias Revix.Mailer.Unsubscribe

  @url "https://example.com/unsub/x?a=1&b=2"
  @settings "https://example.com/settings"

  defp headers(url, settings),
    do: Unsubscribe.put_headers(Swoosh.Email.new(), url, settings).headers

  test "an unsubscribe URL offers one-click unsubscribe" do
    assert headers(@url, @settings) == %{
             "List-Unsubscribe" => "<#{@url}>",
             "List-Unsubscribe-Post" => "List-Unsubscribe=One-Click"
           }
  end

  test "the settings page stands in without one-click" do
    assert headers(nil, @settings) == %{"List-Unsubscribe" => "<#{@settings}>"}
  end

  test "no URLs add no headers" do
    assert headers(nil, nil) == %{}
  end

  test "footer lines link the unsubscribe URL, escaped in HTML" do
    assert Unsubscribe.text_line(@url) == "Unsubscribe: #{@url}\n"

    assert Unsubscribe.html_line(@url) ==
             ~s(<a href="https://example.com/unsub/x?a=1&amp;b=2">Unsubscribe</a>. )
  end

  test "footer lines are empty without a URL" do
    assert Unsubscribe.text_line(nil) == ""
    assert Unsubscribe.html_line(nil) == ""
  end
end
