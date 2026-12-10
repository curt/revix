defmodule Revix.MarkdownTest do
  use ExUnit.Case, async: true

  alias Revix.Markdown

  describe "to_safe_html/1" do
    test "renders markdown formatting" do
      assert Markdown.to_safe_html("**bold** and *em* and [link](https://example.com)") ==
               {:ok,
                ~s(<p><strong>bold</strong> and <em>em</em> and <a href="https://example.com">link</a></p>)}
    end

    test "removes script blocks" do
      assert {:ok, html} = Markdown.to_safe_html("hi\n\n<script>alert(1)</script>")
      refute html =~ "<script"
      assert html =~ "<p>hi</p>"
    end

    test "removes javascript: link targets" do
      assert {:ok, html} = Markdown.to_safe_html("[x](javascript:alert(1))")
      refute html =~ "javascript:"
    end

    test "removes event handler attributes from raw html" do
      assert {:ok, html} = Markdown.to_safe_html(~s{<div><img src="x" onerror="alert(1)"></div>})
      refute html =~ "onerror"
    end

    test "keeps the basic tags remote servers send" do
      remote = ~s(<p>Hello <a href="https://remote.example/@a" class="mention">@a</a><br>bye</p>)
      assert {:ok, html} = Markdown.to_safe_html(remote)
      assert html =~ ~s(<a href="https://remote.example/@a">@a</a>)
      assert html =~ "<br"
    end

    test "returns an error when markdown cannot be rendered" do
      assert {:error, [_ | _]} = Markdown.to_safe_html("<div>\nunclosed")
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
               {:ok, ~s(<p>Before</p><img src="#{@ref}" /><p>After</p>)}
    end

    test "unwraps references inside nested blocks" do
      assert Markdown.to_entry_html("> ![a](#{@ref})") ==
               {:ok, ~s(<blockquote><img src="#{@ref}" /></blockquote>)}
    end

    test "turns a reference inside text into its bracket text" do
      assert Markdown.to_entry_html("x ![a &amp; b](#{@ref}) y") ==
               {:ok, "<p>x a &amp; b y</p>"}
    end

    test "unwraps a paragraph holding only references into markers" do
      two = ~s(<img src="#{@ref}" /><img src="attachment:Bb3dEf5GhJk" />)

      assert Markdown.to_entry_html("![a](#{@ref})\n![b](attachment:Bb3dEf5GhJk)") ==
               {:ok, two}

      assert Markdown.to_entry_html("![a](#{@ref})  \n![b](attachment:Bb3dEf5GhJk)") ==
               {:ok, two}
    end

    test "turns a paragraph of references into bracket text if any id is invalid" do
      assert Markdown.to_entry_html("![a](#{@ref})\n![b](attachment:bad)") ==
               {:ok, "<p>a b</p>"}
    end

    test "unwraps a reference alone in a tight list item, keeping the item" do
      assert Markdown.to_entry_html("- ![a](#{@ref})\n- x ![b](#{@ref})") ==
               {:ok, ~s(<ul><li><img src="#{@ref}" /></li><li>x b</li></ul>)}
    end

    test "turns an image whose source was stripped into its alt text" do
      assert Markdown.to_entry_html("![a](<#{@ref}>)") == {:ok, "<p>a</p>"}
      assert Markdown.to_entry_html("x ![a](<#{@ref}>) y") == {:ok, "<p>x a y</p>"}
    end

    test "strips references whose id isn't a Base58 id" do
      assert {:ok, html} = Markdown.to_entry_html("![a](attachment:not-an-id)")
      refute html =~ "attachment:"
    end

    test "keeps http images" do
      assert Markdown.to_entry_html("![a](https://example.com/a.png)") ==
               {:ok, ~s(<p><img src="https://example.com/a.png" alt="a" /></p>)}
    end

    test "returns an error when markdown cannot be rendered" do
      assert {:error, [_ | _]} = Markdown.to_entry_html("<div>\nunclosed")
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
