defmodule Revix.Uploaders.ConvertTest do
  use ExUnit.Case, async: true

  alias Revix.Uploaders.Convert

  describe "executable/1" do
    test "is magick when ImageMagick 7 is installed" do
      assert Convert.executable(fn "magick" -> "/usr/bin/magick" end) == :magick
    end

    test "falls back to convert without magick" do
      assert Convert.executable(fn "magick" -> nil end) == :convert
    end
  end

  describe "bounded/1,2" do
    test "runs the installed executable" do
      assert {program, _args} = Convert.bounded([])
      assert program == Convert.executable()

      assert {^program, _args, :jpg} = Convert.bounded([], :jpg)
    end

    test "lets the pixel cache spill to 1GiB of disk" do
      {_, args} = Convert.bounded([])
      assert ["-limit", "disk", "1GiB"] in chunks(args.("in", "out"), 3)
    end
  end

  describe "bounded/3" do
    test "hints the JPEG decode size before the input" do
      {_, args, :jpg} = Convert.bounded(~w(-strip), :jpg, decode_size: "2400x2400")
      {before_input, ["in" | rest]} = Enum.split_while(args.("in", "out"), &(&1 != "in"))

      assert ["-define", "jpeg:size=2400x2400"] in chunks(before_input, 2)
      assert rest == ~w(-strip out)
    end

    test "adds no hint without decode_size" do
      {_, args, :png} = Convert.bounded([], :png, [])
      refute Enum.any?(args.("in", "out"), &String.starts_with?(&1, "jpeg:size"))
    end
  end

  defp chunks(list, n), do: Enum.chunk_every(list, n, 1, :discard)
end
