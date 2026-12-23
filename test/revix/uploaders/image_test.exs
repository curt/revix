defmodule Revix.Uploaders.ImageTest do
  use ExUnit.Case, async: true

  alias Revix.Uploaders.Image

  @test_jpg Path.expand("../../support/fixtures/test.jpg", __DIR__)

  defp file(path, name), do: %Waffle.File{path: path, file_name: name}

  describe "validate/1" do
    test "accepts a valid JPEG file" do
      assert :ok = Image.validate({file(@test_jpg, "photo.jpg"), nil})
    end

    test "accepts a .jpeg extension" do
      assert :ok = Image.validate({file(@test_jpg, "photo.jpeg"), nil})
    end

    test "rejects a disallowed extension" do
      assert {:error, _} = Image.validate({file(@test_jpg, "photo.bmp"), nil})
    end

    test "rejects a file with wrong magic bytes" do
      tmp =
        System.tmp_dir!() |> Path.join("not_an_image_#{Revix.Ecto.Base58Id.autogenerate()}.jpg")

      File.write!(tmp, "this is not an image")
      on_exit(fn -> File.rm(tmp) end)
      assert {:error, _} = Image.validate({file(tmp, "fake.jpg"), nil})
    end
  end

  describe "filename/2" do
    test "returns the version atom" do
      assert Image.filename(:original, nil) == :original
      assert Image.filename(:thumb, nil) == :thumb
    end
  end

  describe "storage_dir/2" do
    test "returns uploads/images/:id" do
      image = %{id: "abc12345678"}
      assert Image.storage_dir(:original, {nil, image}) == "uploads/images/abc12345678"
    end
  end

  describe "s3_object_headers/2" do
    test "returns content-type header derived from file extension" do
      file = %Waffle.File{path: @test_jpg, file_name: "photo.jpg"}
      assert headers = Image.s3_object_headers(:original, {file, nil})
      assert headers[:content_type] == "image/jpeg"
    end

    test "includes width/height metadata for :large" do
      file = %Waffle.File{path: @test_jpg, file_name: "large.jpg"}
      headers = Image.s3_object_headers(:large, {file, nil})
      assert headers[:meta] == [{"width", "100"}, {"height", "100"}]
    end

    test "includes width/height metadata for :medium" do
      file = %Waffle.File{path: @test_jpg, file_name: "medium.jpg"}
      headers = Image.s3_object_headers(:medium, {file, nil})
      assert headers[:meta] == [{"width", "100"}, {"height", "100"}]
    end

    test "omits dimension metadata for :original" do
      file = %Waffle.File{path: @test_jpg, file_name: "original.jpg"}
      headers = Image.s3_object_headers(:original, {file, nil})
      refute Keyword.has_key?(headers, :meta)
    end

    test "omits dimension metadata for :thumb" do
      file = %Waffle.File{path: @test_jpg, file_name: "thumb.jpg"}
      headers = Image.s3_object_headers(:thumb, {file, nil})
      refute Keyword.has_key?(headers, :meta)
    end

    test "omits dimension metadata when the file cannot be read" do
      file = %Waffle.File{path: "/nonexistent/path.jpg", file_name: "large.jpg"}
      headers = Image.s3_object_headers(:large, {file, nil})
      refute Keyword.has_key?(headers, :meta)
    end

    test "omits dimension metadata when the file is not a valid image" do
      tmp =
        System.tmp_dir!() |> Path.join("not_an_image_#{Revix.Ecto.Base58Id.autogenerate()}.jpg")

      File.write!(tmp, "this is not an image")
      on_exit(fn -> File.rm(tmp) end)

      file = %Waffle.File{path: tmp, file_name: "large.jpg"}
      headers = Image.s3_object_headers(:large, {file, nil})
      refute Keyword.has_key?(headers, :meta)
    end
  end

  describe "served_content_type/2" do
    test "is image/jpeg for every transformed version, whatever was uploaded" do
      png = %Revix.Media.Image{content_type: "image/png"}

      for version <- [:large, :medium, :thumb] do
        assert {_program, _args, :jpg} = Image.transform(version, nil)
        assert Image.served_content_type(png, version) == "image/jpeg"
      end
    end

    test "is the upload's own type for :original" do
      png = %Revix.Media.Image{content_type: "image/png"}
      assert Image.served_content_type(png, :original) == "image/png"
    end
  end

  describe "transform/2" do
    test ":original auto-orients and strips, keeping the upload's format" do
      {_program, args} = Image.transform(:original, nil)
      assert command(args) =~ "-auto-orient -strip"
    end

    @tag :tmp_dir
    test ":original drops embedded metadata", %{tmp_dir: dir} do
      path = Path.join(dir, "in.png")
      {program, args} = Image.transform(:original, nil)

      {_, 0} =
        System.cmd(to_string(program), ~w(-size 4x4 xc:red -set comment secret-spot #{path}))

      assert File.read!(path) =~ "secret-spot"

      {:ok, out} =
        Waffle.Transformations.Convert.apply(program, %Waffle.File{path: path}, args)

      assert Path.extname(out.path) == ".png"
      refute File.read!(out.path) =~ "secret-spot"
    end

    test ":large includes -auto-orient before -strip" do
      {_program, args, :jpg} = Image.transform(:large, nil)
      assert command(args) =~ "-auto-orient -strip"
    end

    test ":medium includes -auto-orient before -strip" do
      {_program, args, :jpg} = Image.transform(:medium, nil)
      assert command(args) =~ "-auto-orient -strip"
    end

    test ":thumb includes -auto-orient before -strip" do
      {_program, args, :jpg} = Image.transform(:thumb, nil)
      assert command(args) =~ "-auto-orient -strip"
    end

    test "resized versions decode JPEGs at twice their size" do
      for {version, hint} <- [large: "2400x2400", medium: "1600x1600", thumb: "600x600"] do
        {_program, args, :jpg} = Image.transform(version, nil)
        assert command(args) =~ "-define jpeg:size=#{hint} input"
      end
    end

    test "resized versions orient, strip, size and encode in order" do
      expected = [
        large: "-resize 1200x1200>",
        medium: "-resize 800x800>",
        thumb: "-thumbnail 300x300^ -gravity center -extent 300x300"
      ]

      for {version, sizing} <- expected do
        {_program, args, :jpg} = Image.transform(version, nil)

        assert command(args) =~
                 " input -auto-orient -strip #{sizing} -quality 85 -format jpg output"
      end
    end

    test ":original decodes at full size" do
      {_program, args} = Image.transform(:original, nil)
      refute command(args) =~ "jpeg:size"
    end

    test ":thumb crops to a square of thumb_size/0" do
      size = Image.thumb_size()
      {_program, args, :jpg} = Image.transform(:thumb, nil)

      assert size == 300
      assert command(args) =~ "-thumbnail #{size}x#{size}^"
      assert command(args) =~ "-extent #{size}x#{size}"
    end
  end

  test "all versions apply resource limits before opening the input" do
    for version <- [:original, :large, :medium, :thumb] do
      args = version |> Image.transform(nil) |> elem(1)
      {limits, ["input" | _]} = Enum.split_while(args.("input", "output"), &(&1 != "input"))
      assert "time" in limits
      assert "memory" in limits
      assert "list-length" in limits
      assert "width" in limits
      assert "height" in limits
    end
  end

  defp command(args), do: Enum.join(args.("input", "output"), " ")

  describe "public_url/2" do
    test "converts a root-relative URL to an absolute one" do
      image = %{id: "iiiiiiiiiii", file: "large.jpg"}
      url = Image.public_url(image, :large)
      assert url == "http://localhost:4000/uploads/images/iiiiiiiiiii/large.jpg"
    end
  end
end

defmodule Revix.Uploaders.ImageAssetHostTest do
  # async: false — these tests mutate the global `:waffle, :asset_host` env,
  # which other async tests (e.g. Revix.Uploaders.ImageTest) read.
  use ExUnit.Case, async: false

  alias Revix.Uploaders.Image

  setup do
    previous = Application.get_env(:waffle, :asset_host)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:waffle, :asset_host)
      else
        Application.put_env(:waffle, :asset_host, previous)
      end
    end)

    :ok
  end

  describe "public_url/2" do
    test "keeps a protocol-relative URL as-is" do
      Application.put_env(:waffle, :asset_host, "//cdn.example.test")

      url = Image.public_url(%{id: "iiiiiiiiiii", file: "large.jpg"}, :large)
      assert url == "//cdn.example.test/uploads/images/iiiiiiiiiii/large.jpg"
    end

    test "keeps an absolute URL as-is" do
      Application.put_env(:waffle, :asset_host, "https://cdn.example.test")

      url = Image.public_url(%{id: "iiiiiiiiiii", file: "large.jpg"}, :large)
      assert url == "https://cdn.example.test/uploads/images/iiiiiiiiiii/large.jpg"
    end
  end
end
