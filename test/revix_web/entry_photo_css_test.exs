defmodule RevixWeb.EntryPhotoCssTest do
  # The show pages give entry photos `entry-photo w-auto` plus width/height
  # attributes. Only this stylesheet rule turns those attributes into a box
  # reserved before the photo loads (where the browser supports typed attr()),
  # so pin it here: a renamed class or dropped rule would otherwise pass every
  # template test. The layout itself was checked by measuring in a browser.
  use ExUnit.Case, async: true

  @css File.read!(Path.expand("../../assets/css/app.css", __DIR__))

  defp entry_photo_rule do
    [_, block] =
      Regex.run(
        ~r/@supports \(width: calc\(attr\(width type\(<number>\)\) \* 1px\)\) \{\s*\.entry-photo\[width\]\[height\] \{(.*?)\n  \}/s,
        @css
      )

    block
  end

  test "only applies the entry-photo rule where typed attr() is supported" do
    assert entry_photo_rule()
  end

  test "takes the photo's width from its width attribute, overriding w-auto" do
    assert entry_photo_rule() =~ ~r/\bwidth: calc\(attr\(width type\(<number>\)\) \* 1px\);/
  end

  test "caps the width so the height stays within the same max height as the template" do
    assert entry_photo_rule() =~
             ~r/max-width: min\(\s*100%,\s*calc\(min\(80vh, 800px\) \* attr\(width type\(<number>\)\) \/ attr\(height type\(<number>\)\)\)\s*\);/
  end
end
