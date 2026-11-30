defmodule Revix.Uploaders.GpxTest do
  use ExUnit.Case, async: true

  alias Revix.Uploaders.Gpx
  alias Revix.Uploaders.Validation

  @walk Path.expand("../../support/fixtures/traces/walk_with_stops.gpx", __DIR__)
  @jpg Path.expand("../../support/fixtures/test.jpg", __DIR__)

  defp file(path, name), do: %Waffle.File{path: path, file_name: name}

  defp tmp_file(contents) do
    path = Path.join(System.tmp_dir!(), "gpx_test_#{System.unique_integer([:positive])}.gpx")
    File.write!(path, contents)
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "Validation.validate_gpx/1" do
    test "accepts a GPX file" do
      assert :ok = Validation.validate_gpx(file(@walk, "walk.gpx"))
    end

    test "accepts an upper-case extension" do
      assert :ok = Validation.validate_gpx(file(@walk, "WALK.GPX"))
    end

    test "accepts a byte-order mark and whitespace before a bare gpx root" do
      path = tmp_file(<<0xEF, 0xBB, 0xBF>> <> "\n  <gpx version=\"1.1\"></gpx>")
      assert :ok = Validation.validate_gpx(file(path, "walk.gpx"))
    end

    test "rejects another extension" do
      assert {:error, "invalid file type"} = Validation.validate_gpx(file(@walk, "walk.xml"))
    end

    test "rejects content that is not XML" do
      assert {:error, "invalid file type"} = Validation.validate_gpx(file(@jpg, "walk.gpx"))
    end

    test "rejects XML whose root is not gpx" do
      path = tmp_file(~s(<?xml version="1.0"?>\n<kml><Document></Document></kml>))
      assert {:error, "invalid file type"} = Validation.validate_gpx(file(path, "walk.gpx"))
    end

    test "only looks for the gpx root in the first kilobyte" do
      path =
        tmp_file(
          ~s(<?xml version="1.0"?>\n<!--) <> String.duplicate("x", 1100) <> "--><gpx></gpx>"
        )

      assert {:error, "invalid file type"} = Validation.validate_gpx(file(path, "walk.gpx"))
    end

    test "rejects a missing file" do
      assert {:error, "invalid file type"} =
               Validation.validate_gpx(file("/nonexistent/walk.gpx", "walk.gpx"))
    end
  end

  describe "uploader" do
    test "validate/1 checks the file's content" do
      assert :ok = Gpx.validate({file(@walk, "walk.gpx"), nil})
      assert {:error, _} = Gpx.validate({file(@jpg, "walk.gpx"), nil})
    end

    test "filename/2 is the stored file's root name" do
      assert Gpx.filename(:original, {file(@walk, "raw.gpx"), nil}) == "raw"
      assert Gpx.filename(:original, {file(@walk, "trace.gpx"), nil}) == "trace"
    end

    test "storage_dir/2 is uploads/traces/:id" do
      assert Gpx.storage_dir(:original, {nil, %{id: "abc12345678"}}) ==
               "uploads/traces/abc12345678"
    end

    test "s3_object_headers/2 serves GPX" do
      assert Gpx.s3_object_headers(:original, {file(@walk, "trace.gpx"), nil}) ==
               [content_type: "application/gpx+xml"]
    end

    test "only an original version is kept" do
      assert Gpx.__versions() == [:original]
    end
  end

  describe "public_url/2" do
    test "is an absolute URL for a locally stored file" do
      trace = %{id: "abc12345678", file: %{file_name: "trace.gpx", updated_at: nil}}

      assert Gpx.public_url(trace, :file) ==
               Revix.URLs.absolute_url("/uploads/traces/abc12345678/trace.gpx")
    end

    test "picks the field it is given" do
      trace = %{id: "abc12345678", raw_file: %{file_name: "raw.gpx", updated_at: nil}}

      assert Gpx.public_url(trace, :raw_file) =~ "/uploads/traces/abc12345678/raw.gpx"
    end
  end
end

defmodule Revix.Uploaders.GpxAssetHostTest do
  # async: false — these tests mutate the global `:waffle, :asset_host` env,
  # which other async tests read.
  use ExUnit.Case, async: false

  alias Revix.Uploaders.Gpx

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

      assert Gpx.public_url(%{id: "ttttttttttt", file: "trace.gpx"}, :file) ==
               "//cdn.example.test/uploads/traces/ttttttttttt/trace.gpx"
    end

    test "keeps an absolute URL as-is" do
      Application.put_env(:waffle, :asset_host, "https://cdn.example.test")

      assert Gpx.public_url(%{id: "ttttttttttt", file: "trace.gpx"}, :file) ==
               "https://cdn.example.test/uploads/traces/ttttttttttt/trace.gpx"
    end
  end
end
