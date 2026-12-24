defmodule Revix.Media.PurgeUnattachedTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.MediaFixtures

  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.Workers.PurgeUnattachedImagesWorker

  @now ~U[2026-12-15 12:00:00Z]

  defp image_inserted(hours_ago, attrs \\ %{}) do
    %{app_upload: true, inserted_at: DateTime.add(@now, -hours_ago * 3_600, :second)}
    |> Map.merge(attrs)
    |> image_fixture()
  end

  test "deletes images no entry has used for longer than the grace period" do
    old = image_inserted(25)
    recent = image_inserted(23)
    attached = image_inserted(48)
    entry_image_fixture(%{entry_id: checkin_fixture().id, image_id: attached.id})

    assert Media.purge_unattached_images(24, @now) == {:ok, 1}

    refute Repo.get(Image, old.id)
    assert Repo.get(Image, recent.id)
    assert Repo.get(Image, attached.id)
  end

  test "keeps other images, such as imports awaiting their entries" do
    imported = image_inserted(48, %{app_upload: false})

    assert Media.purge_unattached_images(24, @now) == {:ok, 0}
    assert Repo.get(Image, imported.id)
  end

  describe "create_image/2 with :max_unattached" do
    setup do
      %{author_uri: Revix.PeopleFixtures.person_fixture().uri}
    end

    defp upload(author_uri, opts \\ [app_upload: true, max_unattached: 1]) do
      file = %Plug.Upload{
        path: "test/support/fixtures/test.jpg",
        filename: "test.jpg",
        content_type: "image/jpeg"
      }

      Media.create_image(%{file: file, author_uri: author_uri}, opts)
    end

    test "refuses an app upload while that many wait for an entry", %{author_uri: author_uri} do
      waiting = image_fixture(%{author_uri: author_uri, app_upload: true})

      assert upload(author_uri) == {:error, :too_many_unattached}
      assert {:ok, _} = upload(author_uri, max_unattached: 1)

      entry_image_fixture(%{entry_id: checkin_fixture().id, image_id: waiting.id})
      assert {:ok, _} = upload(author_uri)
    end

    test "counts only the person's app uploads", %{author_uri: author_uri} do
      image_fixture(%{author_uri: author_uri})
      image_fixture(%{app_upload: true})

      assert {:ok, _} = upload(author_uri)
    end
  end

  test "the worker purges past the configured grace period" do
    now = DateTime.utc_now(:second)
    old = image_fixture(%{app_upload: true, inserted_at: DateTime.add(now, -25, :hour)})
    recent = image_fixture(%{app_upload: true, inserted_at: DateTime.add(now, -23, :hour)})

    assert :ok = perform_job(PurgeUnattachedImagesWorker, %{})

    refute Repo.get(Image, old.id)
    assert Repo.get(Image, recent.id)
  end
end
