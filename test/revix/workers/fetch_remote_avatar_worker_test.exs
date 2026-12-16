defmodule Revix.Workers.FetchRemoteAvatarWorkerTest do
  use Revix.DataCase, async: false

  alias Revix.Federation.Actors
  alias Revix.Workers.FetchRemoteAvatarWorker

  @jpeg File.read!("test/support/fixtures/test.jpg")
  @icon_url "https://remote.example.com/users/erin/avatar.jpg"

  setup do
    {:ok, person} =
      Actors.upsert_remote_person(%{
        uri: "https://remote.example.com/users/erin",
        public_key: "fake-key",
        username: "erin"
      })

    %{person: person}
  end

  test "stores the person's avatar", %{person: person} do
    Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 200, @jpeg) end)

    assert :ok =
             perform_job(FetchRemoteAvatarWorker, %{
               "person_id" => person.id,
               "icon_url" => @icon_url
             })

    assert %{avatar: %{file_name: "avatar.jpg"}} = Repo.reload!(person)
  end

  test "gives up quietly when the avatar can't be used", %{person: person} do
    Req.Test.stub(:federation, fn conn -> Plug.Conn.send_resp(conn, 200, "<html>") end)

    assert {:discard, :not_an_image} =
             perform_job(FetchRemoteAvatarWorker, %{
               "person_id" => person.id,
               "icon_url" => @icon_url
             })
  end

  test "discards the job when the person is gone" do
    Req.Test.stub(:federation, fn _conn -> flunk("fetched for a missing person") end)

    assert {:discard, :not_found} =
             perform_job(FetchRemoteAvatarWorker, %{
               "person_id" => Revix.Ecto.Base58Id.autogenerate(),
               "icon_url" => @icon_url
             })
  end
end
