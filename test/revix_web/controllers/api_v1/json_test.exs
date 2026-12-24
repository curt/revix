defmodule RevixWeb.ApiV1.JSONTest do
  use ExUnit.Case, async: true

  alias RevixWeb.ApiV1.{ErrorJSON, PlaceJSON, Responses}

  test "a missing place is null" do
    assert PlaceJSON.data(nil) == nil
  end

  test "reference errors explain the field" do
    assert ErrorJSON.error({:invalid_tag, "x\n"}) == %{
             error: :invalid,
             details: %{
               tags: [
                 ~s("x\\n" must be at most 100 characters, with a letter or digit and no control characters)
               ]
             }
           }

    assert ErrorJSON.error({:too_many_ids, :image_ids, 64}) == %{
             error: :invalid,
             details: %{image_ids: ["must contain at most 64 IDs"]}
           }

    assert ErrorJSON.error({:missing, :image, "abc"}) ==
             %{error: :missing, details: %{kind: :image, id: "abc"}}
  end

  test "changeset messages are interpolated" do
    changeset =
      {%{}, %{name: :string}}
      |> Ecto.Changeset.cast(%{name: "abcd"}, [:name])
      |> Ecto.Changeset.validate_length(:name, max: 2)

    assert ErrorJSON.error(changeset) == %{
             error: :invalid,
             details: %{name: ["should be at most 2 character(s)"]}
           }
  end

  test "shared responses" do
    assert Keyword.keys(Responses.auth()) == [:unauthorized, :forbidden, :too_many_requests]
    assert Keyword.keys(Responses.unprocessable()) == [:unprocessable_entity]
    assert Keyword.keys(Responses.not_found()) == [:not_found]
    assert Responses.security("read") == [%{"oauth" => ["read"]}]
    assert {"Thing", "application/json", :schema} = Responses.ok("Thing", :schema)
  end
end
