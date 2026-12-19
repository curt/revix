defmodule Revix.Mailer.LayoutTest do
  use ExUnit.Case, async: true

  alias Revix.Mailer.Layout

  describe "html/2" do
    test "wraps the body in a full English HTML document titled and escaped" do
      assert Layout.html("Tom & Jerry", "<p>Hi</p>") ==
               """
               <!DOCTYPE html>
               <html lang="en">
               <head>
               <meta charset="utf-8">
               <meta name="viewport" content="width=device-width, initial-scale=1">
               <title>Tom &amp; Jerry</title>
               </head>
               <body style="font-family: sans-serif; line-height: 1.5;">
               <p>Hi</p>
               </body>
               </html>
               """
    end

    test "trims trailing newlines from the body" do
      assert Layout.html("t", "<p>x</p>\n\n") =~ "<p>x</p>\n</body>"
    end
  end

  describe "escape/1" do
    test "escapes HTML metacharacters in any value" do
      assert Layout.escape(~s(<a href="x">&'</a>)) ==
               "&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;"

      assert Layout.escape(42) == "42"
    end
  end
end
