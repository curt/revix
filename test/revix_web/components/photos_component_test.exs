defmodule RevixWeb.PhotosComponentTest do
  use ExUnit.Case, async: true

  alias Revix.Media.Image
  alias RevixWeb.PhotosComponent

  describe "inline_link/1" do
    test "puts the caption's plain text in the brackets" do
      image = %Image{id: "Ab3dEf5GhJk", caption: "A **bright**\n\nsunset", alt: "Sky"}
      assert PhotosComponent.inline_link(image) == "![A bright sunset](attachment:Ab3dEf5GhJk)"
    end

    test "falls back to the alt text, then to nothing" do
      assert PhotosComponent.inline_link(%Image{id: "Ab3dEf5GhJk", caption: "", alt: "Sky"}) ==
               "![Sky](attachment:Ab3dEf5GhJk)"

      assert PhotosComponent.inline_link(%Image{id: "Ab3dEf5GhJk"}) ==
               "![](attachment:Ab3dEf5GhJk)"
    end

    test "drops brackets that would end the reference early" do
      image = %Image{id: "Ab3dEf5GhJk", alt: "a [b] c"}
      assert PhotosComponent.inline_link(image) == "![a b c](attachment:Ab3dEf5GhJk)"
    end

    test "drops backslashes that would escape the closing bracket" do
      image = %Image{id: "Ab3dEf5GhJk", alt: "C:\\"}
      assert PhotosComponent.inline_link(image) == "![C:](attachment:Ab3dEf5GhJk)"
    end
  end
end
