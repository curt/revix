defmodule Revix.MarkdownTest do
  use ExUnit.Case, async: true

  alias Revix.Markdown

  describe "to_safe_html/1" do
    test "renders markdown formatting" do
      assert Markdown.to_safe_html("**bold** and *em* and [link](https://example.com)") ==
               ~s(<p><strong>bold</strong> and <em>em</em> and <a href="https://example.com">link</a></p>)
    end

    test "renders GitHub extensions: strikethrough, tables, bare links" do
      html = Markdown.to_safe_html("~~old~~ https://example.com\n\n| a |\n|---|\n| 1 |")

      assert html =~ "<del>old</del>"
      assert html =~ ~s(<a href="https://example.com">https://example.com</a>)
      assert html =~ "<td>1</td>"
    end

    test "removes script blocks" do
      html = Markdown.to_safe_html("hi\n\n<script>alert(1)</script>")
      refute html =~ "<script"
      assert html =~ "<p>hi</p>"
    end

    test "removes javascript: link targets" do
      html = Markdown.to_safe_html("[x](javascript:alert(1))")
      refute html =~ "javascript:"
    end

    test "removes event handler attributes from raw html" do
      html = Markdown.to_safe_html(~s{<div><img src="x" onerror="alert(1)"></div>})
      refute html =~ "onerror"
    end

    test "keeps the basic tags remote servers send" do
      remote = ~s(<p>Hello <a href="https://remote.example/@a" class="mention">@a</a><br>bye</p>)
      html = Markdown.to_safe_html(remote)
      assert html =~ ~s(<a href="https://remote.example/@a">@a</a>)
      assert html =~ "<br"
    end
  end

  describe "to_entry_html/1" do
    @ref "attachment:Ab3dEf5GhJk"

    test "renders markdown like to_safe_html/1" do
      assert Markdown.to_entry_html("**bold** <script>x</script>") ==
               Markdown.to_safe_html("**bold** <script>x</script>")
    end

    test "unwraps a reference alone in its paragraph into a bare marker" do
      assert Markdown.to_entry_html("Before\n\n  ![Sunset](#{@ref})  \n\nAfter") ==
               ~s(<p>Before</p>\n<img src="#{@ref}" />\n<p>After</p>)
    end

    test "unwraps references inside nested blocks" do
      assert Markdown.to_entry_html("> ![a](#{@ref})") ==
               ~s(<blockquote>\n<img src="#{@ref}" />\n</blockquote>)
    end

    test "turns a reference inside text into its bracket text" do
      assert Markdown.to_entry_html("x ![a &amp; b](#{@ref}) y") ==
               "<p>x a &amp; b y</p>"
    end

    test "unwraps a paragraph holding only references into markers" do
      two = ~s(<img src="#{@ref}" /><img src="attachment:Bb3dEf5GhJk" />)

      assert Markdown.to_entry_html("![a](#{@ref})\n![b](attachment:Bb3dEf5GhJk)") ==
               two

      assert Markdown.to_entry_html("![a](#{@ref})  \n![b](attachment:Bb3dEf5GhJk)") ==
               two
    end

    test "turns a paragraph of references into bracket text if any id is invalid" do
      assert Markdown.to_entry_html("![a](#{@ref})\n![b](attachment:bad)") ==
               "<p>a\nb</p>"
    end

    test "unwraps a reference alone in a tight list item, keeping the item" do
      assert Markdown.to_entry_html("- ![a](#{@ref})\n- x ![b](#{@ref})") ==
               ~s(<ul>\n<li><img src="#{@ref}" /></li>\n<li>x b</li>\n</ul>)
    end

    test "turns an image whose source was stripped into its alt text" do
      assert Markdown.to_entry_html("![a](javascript:alert(1))") == "<p>a</p>"
      assert Markdown.to_entry_html("x ![a](javascript:alert(1)) y") == "<p>x a y</p>"
    end

    test "strips references whose id isn't a Base58 id" do
      html = Markdown.to_entry_html("![a](attachment:not-an-id)")
      refute html =~ "attachment:"
    end

    test "keeps http images" do
      assert Markdown.to_entry_html("![a](https://example.com/a.png)") ==
               ~s(<p><img src="https://example.com/a.png" alt="a" /></p>)
    end
  end

  describe "sanitize/1" do
    test "strips attachment markers from remote html" do
      assert Markdown.sanitize(~s(<img src="attachment:Ab3dEf5GhJk" />)) == "<img />"
    end

    test "returns nil for nil" do
      assert Markdown.sanitize(nil) == nil
    end

    test "strips scripts from stored html" do
      assert Markdown.sanitize("<p>ok</p><script>alert(1)</script>") == "<p>ok</p>alert(1)"
    end
  end
end
