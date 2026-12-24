defmodule Revix.Media do
  @moduledoc """
  Owns entry images: storing uploads, attaching them to entries in order,
  captions, re-transforms, and deleting images no entry uses.
  """

  require Logger

  import Ecto.Query
  alias Revix.Ecto.Base58Id
  alias Revix.Ecto.ImageVersion
  alias Revix.Media.DimensionMetadata
  alias Revix.Media.EntryImage
  alias Revix.Media.Image
  alias Revix.Media.ImageDimension
  alias Revix.Repo

  # App uploads by one person that may wait for an entry.
  @max_unattached 100

  @doc """
  Stores an image. Opts: `:id`, and `:app_upload` for one uploaded ahead of
  its entry. A person may have `:max_unattached` (default 100) of those no
  entry uses; past that, `{:error, :too_many_unattached}`.
  """
  def create_image(attrs, opts \\ []) do
    if Keyword.get(opts, :app_upload, false) and too_many_unattached?(attrs, opts),
      do: {:error, :too_many_unattached},
      else: insert_image(attrs, opts)
  end

  defp too_many_unattached?(%{author_uri: author_uri}, opts) do
    waiting =
      unattached_app_uploads()
      |> where([i], i.author_uri == ^author_uri)
      |> Repo.aggregate(:count)

    waiting >= Keyword.get(opts, :max_unattached, @max_unattached)
  end

  defp unattached_app_uploads do
    from i in Image,
      as: :image,
      where: i.app_upload,
      where: not exists(from ei in EntryImage, where: ei.image_id == parent_as(:image).id)
  end

  defp insert_image(attrs, opts) do
    image =
      case Keyword.fetch(opts, :id) do
        # A caller-supplied ID can be recreated while old files are being
        # removed. Give every incarnation its own storage directory.
        {:ok, id} -> %Image{id: id, storage_key: Base58Id.autogenerate()}
        :error -> %Image{id: Base58Id.autogenerate()}
      end
      |> Map.put(:app_upload, Keyword.get(opts, :app_upload, false))

    case image |> Image.changeset(attrs) |> Repo.insert() do
      {:ok, image} ->
        capture_dimensions(image)
        {:ok, image}

      error ->
        error
    end
  end

  @doc """
  Replaces an image's file and details in place, keeping its id, author, and
  the entries that show it. The previous files remain available until the
  replacement has been stored and the database points to it.
  """
  def replace_image(%Image{} = image, %{file: %Plug.Upload{} = upload} = attrs) do
    {%{file_name: upload.filename, path: upload.path}, image}
    |> Revix.Uploaders.Image.validate()
    |> replace_valid_image(image, attrs)
  end

  # Without a new upload there is nothing to replace the file with.
  def replace_image(%Image{} = image, attrs) do
    changeset = Image.changeset(image, Map.put(attrs, :file, nil))
    {:error, %{changeset | action: :update}}
  end

  # Validate the metadata before casting the upload, which writes to storage.
  defp replace_valid_image(:ok, image, attrs) do
    image
    |> Image.changeset(Map.delete(attrs, :file))
    |> replace_checked_image(image, attrs)
  end

  defp replace_valid_image({:error, reason}, image, attrs) do
    image
    |> Image.changeset(Map.delete(attrs, :file))
    |> Ecto.Changeset.add_error(:file, reason)
    |> Map.put(:action, :update)
    |> then(&{:error, &1})
  end

  defp replace_checked_image(%Ecto.Changeset{valid?: true} = changeset, image, attrs) do
    key = Base58Id.autogenerate()

    changeset
    |> Ecto.Changeset.optimistic_lock(:storage_key, fn _old_key -> key end)
    |> Ecto.Changeset.put_change(:storage_key, key)
    |> Image.changeset(attrs)
    |> Repo.update(stale_error_field: :file)
    |> finish_replacement(image, key, attrs.file.filename)
  end

  defp replace_checked_image(changeset, _image, _attrs),
    do: {:error, %{changeset | action: :update}}

  defp finish_replacement({:ok, image}, previous, _key, _filename) do
    Revix.Uploaders.Image.delete({previous.file, previous})
    capture_dimensions(image)
    {:ok, image}
  end

  defp finish_replacement({:error, _changeset} = error, previous, key, filename) do
    Revix.Uploaders.Image.delete({filename, %{previous | storage_key: key}})
    error
  end

  def get_image(id) do
    case Repo.get(Image, id) do
      nil -> {:error, :not_found}
      image -> {:ok, image}
    end
  end

  def delete_image(%Image{} = image) do
    Revix.Uploaders.Image.delete({image.file, image})
    Repo.delete(image)
  end

  def attach_image_to_entry(entry_id, image_id, position) do
    id = Base58Id.autogenerate()

    %EntryImage{id: id}
    |> EntryImage.changeset(%{entry_id: entry_id, image_id: image_id, position: position})
    |> Repo.insert()
  end

  @doc """
  Makes `image_ids` the entry's images, in that order. Returns the ids of
  images it no longer shows, for `delete_orphaned_images/1` once committed.
  """
  def replace_entry_images(entry_id, image_ids) do
    attached = from(ei in EntryImage, where: ei.entry_id == ^entry_id, select: ei.image_id)
    previous = Repo.all(attached)
    Repo.delete_all(attached)

    image_ids
    |> Enum.with_index()
    |> Enum.each(fn {image_id, position} ->
      {:ok, _} = attach_image_to_entry(entry_id, image_id, position)
    end)

    previous -- image_ids
  end

  def get_images_for_entry(entry_id) do
    Repo.all(
      from(ei in EntryImage,
        where: ei.entry_id == ^entry_id,
        order_by: [asc: ei.position],
        preload: [:image]
      )
    )
    |> Enum.map(& &1.image)
  end

  def update_image(%Image{} = image, attrs) do
    image
    |> Image.update_changeset(attrs)
    |> Repo.update()
  end

  def update_entry_image_position(entry_id, image_id, position) do
    Repo.update_all(
      from(ei in EntryImage,
        where: ei.entry_id == ^entry_id and ei.image_id == ^image_id
      ),
      set: [position: position]
    )
  end

  def remove_image_from_entry(entry_id, image_id) do
    case detach_image(entry_id, image_id) do
      :detached -> maybe_delete_orphaned_image(image_id)
      :not_found -> :ok
    end
  end

  defp detach_image(entry_id, image_id) do
    entry_image =
      Repo.one(
        from(ei in EntryImage,
          where: ei.entry_id == ^entry_id and ei.image_id == ^image_id
        )
      )

    if entry_image do
      Repo.delete(entry_image)
      :detached
    else
      :not_found
    end
  end

  @doc "Deletes each of these images that no entry uses any more."
  def delete_orphaned_images(image_ids), do: Enum.each(image_ids, &maybe_delete_orphaned_image/1)

  @doc """
  Deletes app uploads stored more than `hours` before `now` that no entry
  uses. Returns `{:ok, count}`.
  """
  def purge_unattached_images(hours, now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -hours * 3_600, :second)

    ids =
      Repo.all(from i in unattached_app_uploads(), where: i.inserted_at < ^cutoff, select: i.id)

    {:ok, ids |> Enum.map(&delete_orphaned_image/1) |> Enum.count(& &1)}
  end

  defp maybe_delete_orphaned_image(image_id) do
    delete_orphaned_image(image_id)
    :ok
  end

  # The deleted image, or nil when an entry uses it.
  defp delete_orphaned_image(image_id) do
    {:ok, deleted} =
      Repo.transact(fn ->
        # A foreign-key insert takes a key-share lock on the image. Wait for
        # pending inserts before deciding whether the image has any references.
        image = Repo.one(from i in Image, where: i.id == ^image_id, lock: "FOR UPDATE")
        {:ok, delete_if_unattached(image)}
      end)

    if deleted, do: Revix.Uploaders.Image.delete({deleted.file, deleted})
    deleted
  end

  defp delete_if_unattached(nil), do: nil

  defp delete_if_unattached(image) do
    unless Repo.exists?(from ei in EntryImage, where: ei.image_id == ^image.id) do
      Repo.delete!(image)
    end
  end

  def create_and_attach_images(entry_id, author_uri, uploads) when is_list(uploads) do
    uploads
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {upload, index}, {:ok, acc} ->
      entry_id
      |> create_and_attach_image(author_uri, upload, index)
      |> accumulate_image(acc)
    end)
    |> reverse_images()
  end

  def create_and_attach_images(_entry_id, _author_uri, _), do: {:ok, []}

  defp create_and_attach_image(entry_id, author_uri, upload, index) do
    attrs = %{
      file: upload,
      author_uri: author_uri,
      content_type: upload.content_type,
      original_filename: upload.filename
    }

    with {:ok, image} <- create_image(attrs),
         {:ok, _} <- attach_image_to_entry(entry_id, image.id, index) do
      {:ok, image}
    end
  end

  defp accumulate_image({:ok, image}, acc), do: {:cont, {:ok, [image | acc]}}
  defp accumulate_image({:error, reason}, _acc), do: {:halt, {:error, reason}}

  defp reverse_images({:ok, images}), do: {:ok, Enum.reverse(images)}
  defp reverse_images(error), do: error

  def retransform_images_for_entry(entry_id) do
    entry_id
    |> get_images_for_entry()
    |> Enum.each(&retransform_image/1)
  end

  defp retransform_image(%Image{} = image) do
    ext = Path.extname(image.original_filename)
    temp = Waffle.File.generate_temporary_path(ext)

    Logger.info("[retransform] starting image #{image.id} (#{image.original_filename})")

    result =
      with {:ok, binary} <- fetch_original_binary(image, ext),
           _ =
             Logger.info(
               "[retransform] fetched original for #{image.id} (#{byte_size(binary)} bytes)"
             ),
           :ok <- File.write(temp, binary),
           {:ok, _} <-
             Revix.Uploaders.Image.store({%{filename: "original#{ext}", path: temp}, image}),
           {:ok, updated} <- touch_image_timestamp(image) do
        capture_dimensions(updated)
        {:ok, updated}
      end

    File.rm(temp)

    case result do
      {:ok, _} ->
        Logger.info("[retransform] finished image #{image.id}")

      err ->
        Logger.error("[retransform] failed for image #{image.id}: #{inspect(err)}")
    end

    result
  end

  defp fetch_original_binary(image, ext), do: read_stored_file(image, "original#{ext}")

  defp read_stored_file(image, filename) do
    directory = Revix.Uploaders.Image.storage_path(image)

    case Application.get_env(:waffle, :storage) do
      Waffle.Storage.S3 ->
        bucket = Application.get_env(:waffle, :bucket)
        key = "#{directory}/#{filename}"

        case ExAws.S3.get_object(bucket, key) |> ExAws.request() do
          {:ok, %{body: binary}} -> {:ok, binary}
          {:error, reason} -> {:error, reason}
        end

      _ ->
        prefix = Application.get_env(:waffle, :storage_dir_prefix, "priv/waffle/public")
        path = Path.join([prefix, directory, filename])
        File.read(path)
    end
  end

  defp touch_image_timestamp(%Image{} = image) do
    image
    |> Ecto.Changeset.change(
      file: %{
        file_name: image.file.file_name,
        updated_at: NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      }
    )
    |> Ecto.Changeset.optimistic_lock(:storage_key, &Function.identity/1)
    |> Repo.update(stale_error_field: :file)
  end

  defp capture_dimensions(%Image{} = image) do
    Enum.each(ImageVersion.values(), &capture_version_dimensions(image, &1))
  end

  defp capture_version_dimensions(%Image{id: id} = image, version) do
    case read_version_dimensions(image, "#{version}.jpg") do
      {:ok, width, height} ->
        upsert_dimensions(image.id, version, width, height)

      :error ->
        Logger.warning("[dimensions] failed to capture #{version} for image #{id}")
    end
  end

  defp read_version_dimensions(image, filename) do
    case Application.get_env(:waffle, :storage) do
      Waffle.Storage.S3 -> read_dimensions_from_s3_metadata(image, filename)
      _ -> read_dimensions_from_local_file(image, filename)
    end
  end

  defp read_dimensions_from_s3_metadata(image, filename) do
    bucket = Application.get_env(:waffle, :bucket)
    key = Path.join(Revix.Uploaders.Image.storage_path(image), filename)

    case ExAws.S3.head_object(bucket, key) |> ExAws.request() do
      {:ok, %{headers: headers}} -> DimensionMetadata.parse(headers)
      {:error, _} -> :error
    end
  end

  defp read_dimensions_from_local_file(image, filename) do
    case read_stored_file(image, filename) do
      {:ok, binary} ->
        case ExImageInfo.info(binary) do
          {_mime, width, height, _variant} -> {:ok, width, height}
          nil -> :error
        end

      {:error, _} ->
        :error
    end
  end

  defp upsert_dimensions(image_id, version, width, height) do
    id = Base58Id.autogenerate()

    %ImageDimension{id: id}
    |> ImageDimension.changeset(%{
      image_id: image_id,
      version: version,
      width: width,
      height: height
    })
    |> Repo.insert(
      on_conflict: {:replace, [:width, :height, :updated_at]},
      conflict_target: [:image_id, :version]
    )
  end
end
