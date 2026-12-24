defmodule Revix.MediaTest do
  use Revix.DataCase, async: true

  alias Revix.Media
  alias Revix.Media.ImageDimension

  import Revix.MediaFixtures
  import Revix.EntriesFixtures

  describe "create_image/1" do
    test "creates an image with valid attrs" do
      upload = %Plug.Upload{
        path: "test/support/fixtures/test.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      attrs = %{
        file: upload,
        author_uri: "https://example.com/people/abc",
        content_type: "image/jpeg",
        original_filename: "photo.jpg"
      }

      assert {:ok, image} = Media.create_image(attrs)
      assert image.author_uri == "https://example.com/people/abc"
      assert image.content_type == "image/jpeg"
      assert image.original_filename == "photo.jpg"
      assert image.file
      refute image.app_upload
    end

    test "returns error without required fields" do
      assert {:error, changeset} = Media.create_image(%{})
      refute changeset.valid?
    end

    test "captures real per-version dimensions for :large and :medium" do
      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      attrs = %{
        file: upload,
        author_uri: "https://example.com/people/abc",
        content_type: "image/jpeg",
        original_filename: "photo.jpg"
      }

      assert {:ok, image} = Media.create_image(attrs)

      dimensions =
        Revix.Repo.all(Ecto.Query.from(d in ImageDimension, where: d.image_id == ^image.id))

      large = Enum.find(dimensions, &(&1.version == :large))
      medium = Enum.find(dimensions, &(&1.version == :medium))

      assert large.width == 1200
      assert large.height == 600
      assert medium.width == 800
      assert medium.height == 400
    end

    test "does not persist dimensions for :thumb or :original" do
      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      attrs = %{
        file: upload,
        author_uri: "https://example.com/people/abc",
        content_type: "image/jpeg",
        original_filename: "photo.jpg"
      }

      assert {:ok, image} = Media.create_image(attrs)

      versions =
        Revix.Repo.all(
          Ecto.Query.from(d in ImageDimension, where: d.image_id == ^image.id, select: d.version)
        )

      assert Enum.sort(versions) == [:large, :medium]
    end
  end

  describe "create_image/2" do
    test "uses the id it's given" do
      attrs = %{
        file: %Plug.Upload{
          path: "test/support/fixtures/test.jpg",
          filename: "photo.jpg",
          content_type: "image/jpeg"
        },
        author_uri: "https://example.com/people/abc"
      }

      assert {:ok, %{id: "PHoTo111111"}} = Media.create_image(attrs, id: "PHoTo111111")
      assert {:ok, _} = Media.get_image("PHoTo111111")
    end
  end

  describe "replace_image/2" do
    defp upload(path, name, type),
      do: %Plug.Upload{path: path, filename: name, content_type: type}

    defp versions_on_disk(image) do
      prefix = Application.get_env(:waffle, :storage_dir_prefix, "priv/waffle/public")

      Path.wildcard(Path.join([prefix, Revix.Uploaders.Image.storage_path(image), "*"]))
      |> Enum.map(&Path.basename/1)
    end

    test "swaps the file and its details, and refreshes the dimensions" do
      {:ok, image} =
        Media.create_image(%{
          file: upload("test/support/fixtures/test_large.jpg", "big.jpg", "image/jpeg"),
          author_uri: "https://example.com/people/abc",
          content_type: "image/jpeg",
          original_filename: "big.jpg",
          alt: "Old alt"
        })

      assert "original.jpg" in versions_on_disk(image)

      assert {:ok, replaced} =
               Media.replace_image(image, %{
                 file: upload("test/support/fixtures/test.png", "small.png", "image/png"),
                 content_type: "image/png",
                 original_filename: "small.png",
                 alt: "New alt",
                 caption: "A *caption*"
               })

      assert replaced.id == image.id
      assert replaced.content_type == "image/png"
      assert replaced.original_filename == "small.png"
      assert replaced.alt == "New alt"
      assert replaced.caption_html =~ "<em>caption</em>"
      assert replaced.author_uri == "https://example.com/people/abc"

      files = versions_on_disk(replaced)
      assert "original.png" in files
      refute "original.jpg" in files
      refute "original.jpg" in versions_on_disk(image)
      assert {:ok, ^replaced} = Media.get_image(image.id)

      dimensions =
        Revix.Repo.all(Ecto.Query.from(d in ImageDimension, where: d.image_id == ^image.id))

      assert Enum.sort(Enum.map(dimensions, & &1.version)) == [:large, :medium]
      assert Enum.all?(dimensions, &(&1.width == 64 and &1.height == 64))
    end

    test "keeps the old file when the new one is invalid" do
      {:ok, image} =
        Media.create_image(%{
          file: upload("test/support/fixtures/test.jpg", "a.jpg", "image/jpeg"),
          author_uri: "https://example.com/people/abc"
        })

      assert {:error, %Ecto.Changeset{}} =
               Media.replace_image(image, %{
                 file: upload("mix.exs", "notes.jpg", "image/jpeg")
               })

      assert "original.jpg" in versions_on_disk(image)
      assert {:ok, %{original_filename: nil}} = Media.get_image(image.id)
    end

    test "keeps the current versions when an upload passes validation but cannot be decoded" do
      {:ok, image} =
        Media.create_image(%{
          file: upload("test/support/fixtures/test.jpg", "a.jpg", "image/jpeg"),
          author_uri: "https://example.com/people/abc"
        })

      %{path: path} =
        corrupt_upload =
        upload(
          Path.join(System.tmp_dir!(), "revix-truncated-#{image.id}.jpg"),
          "new.jpg",
          "image/jpeg"
        )

      File.write!(path, binary_part(File.read!("test/support/fixtures/test.jpg"), 0, 16))
      on_exit(fn -> File.rm(path) end)

      assert :ok = Revix.Uploaders.Image.validate({%{path: path, file_name: "new.jpg"}, image})
      assert {:error, %Ecto.Changeset{}} = Media.replace_image(image, %{file: corrupt_upload})
      assert Enum.sort(versions_on_disk(image)) == ~w(large.jpg medium.jpg original.jpg thumb.jpg)
      assert {:ok, ^image} = Media.get_image(image.id)
    end

    test "keeps the old file when the other details are invalid" do
      {:ok, image} =
        Media.create_image(%{
          file: upload("test/support/fixtures/test.jpg", "a.jpg", "image/jpeg"),
          author_uri: "https://example.com/people/abc"
        })

      assert {:error, %Ecto.Changeset{action: :update} = changeset} =
               Media.replace_image(image, %{
                 file: upload("test/support/fixtures/test.png", "b.png", "image/png"),
                 author_uri: nil
               })

      assert %{author_uri: ["can't be blank"]} = errors_on(changeset)

      assert versions_on_disk(image) |> Enum.sort() ==
               ~w(large.jpg medium.jpg original.jpg thumb.jpg)

      assert {:ok, %{author_uri: "https://example.com/people/abc"}} =
               Media.get_image(image.id)
    end
  end

  describe "get_image/1" do
    test "returns image when it exists" do
      image = image_fixture()
      assert {:ok, found} = Media.get_image(image.id)
      assert found.id == image.id
    end

    test "returns error when image does not exist" do
      assert {:error, :not_found} = Media.get_image(Revix.Ecto.Base58Id.autogenerate())
    end
  end

  describe "attach_image_to_entry/3" do
    test "creates a join record" do
      image = image_fixture()
      entry = checkin_fixture()

      assert {:ok, entry_image} = Media.attach_image_to_entry(entry.id, image.id, 0)
      assert entry_image.entry_id == entry.id
      assert entry_image.image_id == image.id
      assert entry_image.position == 0
    end
  end

  describe "get_images_for_entry/1" do
    test "returns images ordered by position" do
      entry = checkin_fixture()
      image1 = image_fixture()
      image2 = image_fixture()
      image3 = image_fixture()

      {:ok, _} = Media.attach_image_to_entry(entry.id, image3.id, 2)
      {:ok, _} = Media.attach_image_to_entry(entry.id, image1.id, 0)
      {:ok, _} = Media.attach_image_to_entry(entry.id, image2.id, 1)

      images = Media.get_images_for_entry(entry.id)
      assert length(images) == 3
      assert Enum.map(images, & &1.id) == [image1.id, image2.id, image3.id]
    end

    test "returns empty list when no images are attached" do
      entry = checkin_fixture()
      assert Media.get_images_for_entry(entry.id) == []
    end
  end

  describe "delete_image/1" do
    test "deletes the image record" do
      image = image_fixture()
      assert {:ok, _} = Media.delete_image(image)
      assert {:error, :not_found} = Media.get_image(image.id)
    end
  end

  describe "update_image/2" do
    test "updates caption and converts to HTML" do
      image = image_fixture()
      assert {:ok, updated} = Media.update_image(image, %{caption: "**bold**"})
      assert updated.caption == "**bold**"
      assert updated.caption_html =~ "<strong>bold</strong>"
    end

    test "clearing a caption clears its rendered HTML" do
      {:ok, image} = Media.update_image(image_fixture(), %{caption: "**old caption**"})

      assert {:ok, updated} = Media.update_image(image, %{caption: nil})
      assert updated.caption == nil
      assert updated.caption_html == nil
    end

    test "updates alt text" do
      image = image_fixture()
      assert {:ok, updated} = Media.update_image(image, %{alt: "A sunset"})
      assert updated.alt == "A sunset"
    end
  end

  describe "update_entry_image_position/3" do
    test "updates the position of an entry image" do
      entry = checkin_fixture()
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(entry.id, image.id, 0)

      {1, _} = Media.update_entry_image_position(entry.id, image.id, 5)

      [updated] = Media.get_images_for_entry(entry.id)
      assert updated.id == image.id
    end
  end

  describe "create_and_attach_images/3" do
    test "returns {:ok, []} for a non-list uploads value" do
      entry = checkin_fixture()

      assert {:ok, []} =
               Media.create_and_attach_images(entry.id, "https://example.com/people/x", nil)
    end

    test "returns {:ok, []} for an empty list" do
      entry = checkin_fixture()

      assert {:ok, []} =
               Media.create_and_attach_images(entry.id, "https://example.com/people/x", [])
    end

    test "creates and attaches each upload" do
      entry = checkin_fixture()

      upload = %Plug.Upload{
        path: "test/support/fixtures/test.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      assert {:ok, images} =
               Media.create_and_attach_images(entry.id, "https://example.com/people/x", [upload])

      assert length(images) == 1
      assert hd(images).content_type == "image/jpeg"
      assert length(Media.get_images_for_entry(entry.id)) == 1
    end

    test "returns the images in upload order" do
      entry = checkin_fixture()

      uploads = [
        upload("test/support/fixtures/test.jpg", "first.jpg", "image/jpeg"),
        upload("test/support/fixtures/test.png", "second.png", "image/png")
      ]

      assert {:ok, images} =
               Media.create_and_attach_images(entry.id, "https://example.com/people/x", uploads)

      assert Enum.map(images, & &1.original_filename) == ["first.jpg", "second.png"]

      assert Enum.map(Media.get_images_for_entry(entry.id), & &1.id) ==
               Enum.map(images, & &1.id)
    end

    @tag :capture_log
    test "stops at the first upload that fails and returns its error" do
      entry = checkin_fixture()

      uploads = [
        upload("mix.exs", "notes.jpg", "image/jpeg"),
        upload("test/support/fixtures/test.jpg", "photo.jpg", "image/jpeg")
      ]

      assert {:error, %Ecto.Changeset{}} =
               Media.create_and_attach_images(entry.id, "https://example.com/people/x", uploads)

      assert Media.get_images_for_entry(entry.id) == []
    end

    test "returns the error when the image can't be attached to the entry" do
      upload = upload("test/support/fixtures/test.jpg", "photo.jpg", "image/jpeg")

      assert {:error, %Ecto.Changeset{}} =
               Media.create_and_attach_images(
                 Revix.Ecto.Base58Id.autogenerate(),
                 "https://example.com/people/x",
                 [upload]
               )
    end
  end

  describe "retransform_images_for_entry/1" do
    test "re-processes stored originals and refreshes the cache-busting timestamp" do
      entry = checkin_fixture()

      upload = %Plug.Upload{
        path: "test/support/fixtures/test.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} =
        Media.create_and_attach_images(entry.id, "https://example.com/people/abc", [upload])

      image
      |> Ecto.Changeset.change(
        file: %{file_name: image.file.file_name, updated_at: ~N[2020-01-01 00:00:00]}
      )
      |> Revix.Repo.update!()

      :ok = Media.retransform_images_for_entry(entry.id)

      {:ok, refreshed} = Media.get_image(image.id)
      assert NaiveDateTime.compare(refreshed.file.updated_at, ~N[2020-01-01 00:00:00]) == :gt
    end

    test "returns :ok when entry has no images" do
      entry = checkin_fixture()
      assert :ok = Media.retransform_images_for_entry(entry.id)
    end

    test "refreshes dimension rows in place rather than duplicating them" do
      entry = checkin_fixture()

      upload = %Plug.Upload{
        path: "test/support/fixtures/test_large.jpg",
        filename: "photo.jpg",
        content_type: "image/jpeg"
      }

      {:ok, [image]} =
        Media.create_and_attach_images(entry.id, "https://example.com/people/abc", [upload])

      :ok = Media.retransform_images_for_entry(entry.id)

      dimensions =
        Revix.Repo.all(Ecto.Query.from(d in ImageDimension, where: d.image_id == ^image.id))

      assert Enum.sort(Enum.map(dimensions, & &1.version)) == [:large, :medium]

      large = Enum.find(dimensions, &(&1.version == :large))
      medium = Enum.find(dimensions, &(&1.version == :medium))
      assert large.width == 1200
      assert large.height == 600
      assert medium.width == 800
      assert medium.height == 400
    end
  end

  describe "remove_image_from_entry/2" do
    test "removes the join record and deletes orphaned image" do
      entry = checkin_fixture()
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(entry.id, image.id, 0)

      assert :ok = Media.remove_image_from_entry(entry.id, image.id)
      assert Media.get_images_for_entry(entry.id) == []
      assert {:error, :not_found} = Media.get_image(image.id)
    end

    test "does not delete image if it is attached to another entry" do
      entry1 = checkin_fixture()
      entry2 = checkin_fixture()
      image = image_fixture()
      {:ok, _} = Media.attach_image_to_entry(entry1.id, image.id, 0)
      {:ok, _} = Media.attach_image_to_entry(entry2.id, image.id, 0)

      assert :ok = Media.remove_image_from_entry(entry1.id, image.id)
      assert Media.get_images_for_entry(entry1.id) == []
      assert {:ok, _} = Media.get_image(image.id)
    end

    test "returns ok when join record does not exist" do
      entry = checkin_fixture()
      assert :ok = Media.remove_image_from_entry(entry.id, Revix.Ecto.Base58Id.autogenerate())
    end
  end
end
