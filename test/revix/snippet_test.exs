defmodule Revix.SnippetTest do
  use ExUnit.Case, async: true

  alias Revix.Snippet

  describe "snippify_html/2" do
    test "reads every paragraph as plain text, separated by spaces" do
      assert Snippet.snippify_html("<p>One.</p><p>Two<br/>three.</p>", 120) == "One. Two three."
    end

    test "keeps inline markup's text joined to its neighbours" do
      html = ~s(<p>See <a href="https://x.example/tags/walk">#<span>walk</span></a>s here</p>)
      assert Snippet.snippify_html(html, 120) == "See #walks here"
    end

    test "leaves out text the remote server hides" do
      html =
        ~s(<p><a href="https://example.com/a/long"><span class="invisible">https://</span>) <>
          ~s(<span class="ellipsis">example.com/a</span><span class="invisible">/long</span></a></p>)

      assert Snippet.snippify_html(html, 120) == "example.com/a"
    end

    test "skips HTML comments" do
      assert Snippet.snippify_html("<p>Before<!-- hidden --> after</p>", 120) == "Before after"
    end

    test "decodes entities to plain text" do
      assert Snippet.snippify_html("<p>Fish &amp; chips &lt;3</p>", 120) == "Fish & chips <3"
    end

    test "truncates at a word boundary with an ellipsis" do
      assert Snippet.snippify_html("<p>one two three four</p>", 9) == "one two ..."
      assert Snippet.snippify_html("<p>one two</p>", 7) == "one two"
    end

    test "is empty for nil or empty HTML" do
      assert Snippet.snippify_html(nil, 120) == ""
      assert Snippet.snippify_html("", 120) == ""
    end
  end

  describe "smarten/1" do
    test "converts triple hyphens to an em dash, not an en dash plus hyphen" do
      assert Snippet.smarten("wait --- what") == "wait — what"
    end

    test "converts double hyphens to an en dash" do
      assert Snippet.smarten("pages 3--5") == "pages 3–5"
    end

    test "converts three dots to an ellipsis" do
      assert Snippet.smarten("and then...") == "and then…"
    end

    test "curls double quotes into opening and closing quotes" do
      assert Snippet.smarten(~s(Getting "toasty!")) == "Getting “toasty!”"
    end

    test "curls single quotes into opening quotes and apostrophes" do
      assert Snippet.smarten("it's 'quoted'") == "it’s ‘quoted’"
    end

    test "opens a quote at the start of text and after brackets or dashes" do
      assert Snippet.smarten(~s|"a" ("b") —'c'|) == "“a” (“b”) —‘c’"
    end

    test "leaves text without markdown punctuation unchanged" do
      assert Snippet.smarten("plain words, nothing else") == "plain words, nothing else"
    end

    test "is idempotent on already-typographic text" do
      text = "“toasty!” — it’s… ‘fine’ – ok"
      assert Snippet.smarten(text) == text
    end
  end

  describe "snippify/2" do
    test "leaves inline photo references out" do
      assert Snippet.snippify("Hi\n\n![Sunset](attachment:Ab3dEf5GhJk)\n\nBye", 100) == "Hi Bye"
    end

    test "returns empty string for empty markdown" do
      assert Snippet.snippify("", 100) == ""
    end

    test "keeps unbalanced markup as text and drops raw HTML" do
      assert Snippet.snippify("I love `code", 100) == "I love `code"
      assert Snippet.snippify("Hi <div>open", 100) == "Hi open"
    end

    test "extracts text from allowed content tags" do
      markdown = """
      Paragraph with *emphasis* and **strong**.

      - item one
      - item two
      """

      assert Snippet.snippify(markdown, 300) ==
               "Paragraph with emphasis and strong. item one item two"
    end

    test "drops text from block tags like headings, code blocks, and quotes" do
      markdown = """
      # Hidden heading

      ```
      hidden code block
      ```

      > Hidden quote

      Visible paragraph
      """

      assert Snippet.snippify(markdown, 300) == "Visible paragraph"
    end

    test "drops tables" do
      markdown = """
      | Hidden | table |
      |--------|-------|
      | 1      | 2     |

      Visible paragraph
      """

      assert Snippet.snippify(markdown, 300) == "Visible paragraph"
    end

    test "keeps the text of inline links, code, and strikethrough" do
      markdown = "Lunch with [Ana](https://example.com), ran `mix test`, ~~old~~ new."

      assert Snippet.snippify(markdown, 300) == "Lunch with Ana, ran mix test, old new."
    end

    test "keeps a link that stands alone in its paragraph" do
      assert Snippet.snippify("[Link text](https://example.com)", 300) == "Link text"
    end

    test "normalizes excessive whitespace in output" do
      markdown = "first\n\n\nsecond"
      assert Snippet.snippify(markdown, 300) == "first second"
    end

    test "truncates and appends ellipsis when content exceeds max" do
      assert Snippet.snippify("one two three four", 10) == "one two ..."
    end

    test "does not append ellipsis when content fits max exactly" do
      assert Snippet.snippify("one two", 7) == "one two"
    end

    test "returns empty string when max is zero or negative" do
      assert Snippet.snippify("one two", 0) == ""
      assert Snippet.snippify("one two", -10) == ""
    end

    test "returns empty string when max is non-integer for binary markdown" do
      assert Snippet.snippify("one two", :infinity) == ""
    end

    test "coerces non-binary markdown to string before processing" do
      assert Snippet.snippify(12345, 10) == "12345"
    end

    test "coerces non-binary markdown then still applies max guards" do
      assert Snippet.snippify(12345, 0) == ""
    end

    test "returns empty string when first word cannot fit within max" do
      assert Snippet.snippify("encyclopedia tiny", 3) == ""
    end
  end
end
