defmodule Revix.OversizedIdTest do
  @moduledoc """
  Rows whose id is above 64 bits, which only an import or manual edit could
  have stored: they load, but can't be used by id.
  """
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures

  alias Revix.Entries
  alias Revix.Entries.Entry

  @oversized "zzzzzzzzzzz"

  setup do
    checkin = checkin_fixture()
    Repo.query!("UPDATE entries SET id = $1 WHERE id = $2", [@oversized, checkin.id])
    %{uri: checkin.uri}
  end

  test "load in lists and by URI", %{uri: uri} do
    assert [%Entry{id: @oversized}] = Repo.all(where(Entry, uri: ^uri))
    assert {:ok, %Entry{id: @oversized}} = Entries.get_entry_by_uri(uri)
  end

  test "aren't found by id" do
    assert Entries.get_entry(@oversized) == {:error, :not_found}
  end

  test "can't be updated, deleted or preloaded", %{uri: uri} do
    {:ok, entry} = Entries.get_entry_by_uri(uri)

    assert_raise Ecto.ChangeError, fn ->
      entry |> Ecto.Changeset.change(name: "New") |> Repo.update()
    end

    assert_raise Ecto.ChangeError, fn -> Repo.delete(entry) end
    assert_raise Ecto.Query.CastError, fn -> Repo.preload(entry, :entry_images) end
  end
end
