defmodule Revix.ImportConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Revix.EntriesFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Revix.Ecto.Base58Id
  alias Revix.Imports
  alias Revix.Media
  alias Revix.Media.Image
  alias Revix.People.Scope
  alias Revix.Places.Place
  alias Revix.Repo

  test "simultaneous PUTs for one place ID create it once and skip the retry" do
    id = Base58Id.autogenerate()
    supervisor = start_supervised!(Task.Supervisor)
    parent = self()
    scope = %Scope{role: :owner}
    attrs = %{"name" => "Shared place", "latitude" => 1, "longitude" => 2}
    url_fn = fn place -> "https://example.test/places/#{place.id}/#{place.slug}" end

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from place in Place, where: place.id == ^id)
      end)
    end)

    first =
      on_connection(supervisor, fn ->
        Imports.put_place(scope, id, attrs,
          url_fn: url_fn,
          uri_fn: fn place_id ->
            send(parent, :first_will_insert)

            receive do
              :finish_insert -> "https://example.test/places/#{place_id}"
            after
              5_000 -> raise "test never released first import"
            end
          end
        )
      end)

    assert_receive :first_will_insert, 2_000

    second =
      on_connection(supervisor, fn ->
        send(parent, :second_started)

        Imports.put_place(scope, id, attrs,
          url_fn: url_fn,
          uri_fn: fn place_id ->
            send(parent, :second_will_insert)
            "https://example.test/places/#{place_id}"
          end
        )
      end)

    assert_receive :second_started, 2_000

    early_insert =
      receive do
        :second_will_insert -> true
      after
        300 -> false
      end

    send(first.pid, :finish_insert)
    refute early_insert, "the second request also tried to insert the same ID"
    assert {:ok, :created, %{id: ^id}} = Task.await(first)
    assert {:ok, :skipped, %{id: ^id}} = Task.await(second)
  end

  test "an attachment committed during orphan cleanup keeps the photo and its files" do
    {entry, image} =
      Sandbox.unboxed_run(Repo, fn ->
        author = "https://example.test/author"
        entry = post_fixture(%{author_uri: author})

        {:ok, image} =
          Media.create_image(%{
            author_uri: author,
            file: %Plug.Upload{path: "test/support/fixtures/test.jpg", filename: "photo.jpg"}
          })

        {entry, image}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete!(entry)
        if current = Repo.get(Image, image.id), do: Media.delete_image(current)
      end)
    end)

    supervisor = start_supervised!(Task.Supervisor)
    parent = self()

    attach =
      on_connection(supervisor, fn ->
        Repo.transaction(fn ->
          {:ok, _} = Media.attach_image_to_entry(entry.id, image.id, 0)
          send(parent, {:attached, backend_pid()})

          receive do
            :commit_attachment -> :ok
          after
            5_000 -> raise "test never released attachment transaction"
          end
        end)
      end)

    assert_receive {:attached, attachment_backend}, 2_000

    cleanup =
      on_connection(supervisor, fn ->
        send(parent, {:cleaning, backend_pid()})
        Media.delete_orphaned_images([image.id])
      end)

    assert_receive {:cleaning, cleanup_backend}, 2_000
    wait_for_blocked_cleanup(cleanup_backend, attachment_backend)
    send(attach.pid, :commit_attachment)
    assert {:ok, :ok} = Task.await(attach)
    assert :ok = Task.await(cleanup)

    assert [%Image{id: id}] =
             Sandbox.unboxed_run(Repo, fn -> Media.get_images_for_entry(entry.id) end)

    assert id == image.id
    prefix = Application.fetch_env!(:waffle, :storage_dir_prefix)
    path = Path.join([prefix, Revix.Uploaders.Image.storage_path(image), "original.jpg"])
    assert File.regular?(path)
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  defp wait_for_blocked_cleanup(cleanup, attachment) do
    Sandbox.unboxed_run(Repo, fn ->
      assert_blocked_cleanup(cleanup, attachment, System.monotonic_time(:millisecond) + 2_000)
    end)
  end

  defp assert_blocked_cleanup(cleanup, attachment, deadline) do
    %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1)", [cleanup])

    unless attachment in blockers do
      assert System.monotonic_time(:millisecond) < deadline, "cleanup never waited for attachment"
      assert_blocked_cleanup(cleanup, attachment, deadline)
    end
  end

  defp on_connection(supervisor, callback) do
    Task.Supervisor.async_nolink(supervisor, fn -> Sandbox.unboxed_run(Repo, callback) end)
  end
end
