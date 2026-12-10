defmodule RevixWeb.CoreComponentsTest do
  use ExUnit.Case, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  defp render_map(attrs \\ []) do
    assigns = Map.new(attrs)

    rendered_to_string(~H"""
    <RevixWeb.CoreComponents.map class={assigns[:class]} />
    """)
  end

  describe "sentence/1" do
    defp sentence(text) do
      assigns = %{text: text}

      rendered_to_string(~H"""
      <RevixWeb.CoreComponents.sentence text={@text}>
        <:part name="who"><b>Ada</b></:part><:part name="where"><i>Paris</i></:part>
      </RevixWeb.CoreComponents.sentence>
      """)
    end

    test "fills each placeholder with its part, in the text's order" do
      assert sentence("%{where}: %{who} was here.") == "<i>Paris</i>: <b>Ada</b> was here."
    end

    test "escapes the text around the parts" do
      assert sentence("<%{who}> & co") == "&lt;<b>Ada</b>&gt; &amp; co"
    end

    test "drops the whitespace the formatter puts around a part" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <RevixWeb.CoreComponents.sentence text="See %{link}.">
          <:part name="link">
            <a href="/x">x</a>
          </:part>
        </RevixWeb.CoreComponents.sentence>
        """)

      assert html == ~s(See <a href="/x">x</a>.)
    end

    test "leaves a placeholder without a part as written" do
      assert sentence("%{who} met %{whom}") == "<b>Ada</b> met %{whom}"
    end
  end

  describe "map/1" do
    test "renders a div with id=map" do
      assert render_map() =~ ~s(id="map")
    end

    test "includes rounded class by default" do
      assert render_map() =~ "rounded"
    end

    test "merges additional classes" do
      html = render_map(class: "h-64")
      assert html =~ "rounded"
      assert html =~ "h-64"
    end
  end

  describe "draft_submit_buttons/1" do
    defp render_draft_buttons do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <RevixWeb.CoreComponents.draft_submit_buttons />
        """)

      LazyHTML.from_fragment(html)
    end

    defp button_for(doc, value), do: LazyHTML.query(doc, ~s(button[value="#{value}"]))

    test "renders Save as Draft, View and Publish submit buttons in order" do
      doc = render_draft_buttons()
      buttons = LazyHTML.query(doc, "button[type=submit][name=action]")

      assert Enum.map(buttons, &(LazyHTML.attribute(&1, "value") |> hd())) ==
               ["draft", "view", "publish"]

      assert Enum.map(buttons, &String.trim(LazyHTML.text(&1))) ==
               ["Save as Draft", "View", "Publish…"]
    end

    test "keeps each label on one line and lets the row wrap instead" do
      doc = render_draft_buttons()
      [row_class] = doc |> LazyHTML.query("div") |> LazyHTML.attribute("class")

      assert "flex-wrap" in String.split(row_class)

      for value <- ["draft", "view", "publish"] do
        [class] = doc |> button_for(value) |> LazyHTML.attribute("class")
        assert "whitespace-nowrap" in String.split(class)
      end
    end

    test "styles Publish as the primary action" do
      [class] = render_draft_buttons() |> button_for("publish") |> LazyHTML.attribute("class")
      assert "btn-primary" in String.split(class)
    end
  end

  describe "confirm_dialog/1" do
    defp render_dialog(attrs \\ []) do
      assigns =
        Map.merge(
          %{
            id: "delete-thing",
            show: true,
            title: "Delete this thing?",
            on_cancel: "cancel_delete",
            on_confirm: "confirm_delete",
            confirm_label: "Delete",
            confirm_class: "btn-error"
          },
          Map.new(attrs)
        )

      rendered_to_string(~H"""
      <RevixWeb.CoreComponents.confirm_dialog
        id={@id}
        show={@show}
        title={@title}
        on_cancel={@on_cancel}
        on_confirm={@on_confirm}
        confirm_label={@confirm_label}
        confirm_class={@confirm_class}
      >
        <p class="py-4">It goes away for good.</p>
      </RevixWeb.CoreComponents.confirm_dialog>
      """)
      |> LazyHTML.from_fragment()
    end

    defp attr_of(doc, selector, name),
      do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

    test "renders nothing when not shown" do
      assert render_dialog(show: false) |> LazyHTML.query("dialog") |> Enum.count() == 0
    end

    test "is opened as a modal by the ConfirmDialog hook, not by the open attribute" do
      doc = render_dialog()

      assert attr_of(doc, "dialog#delete-thing", "phx-hook") == ["ConfirmDialog"]
      assert attr_of(doc, "dialog#delete-thing", "open") == []
    end

    test "keeps LiveView patches from removing the open attribute showModal sets" do
      [mounted] = attr_of(render_dialog(), "dialog#delete-thing", "phx-mounted")
      assert mounted =~ "ignore_attrs"
      assert mounted =~ "open"
    end

    test "is labelled by its title" do
      doc = render_dialog()
      [labelledby] = attr_of(doc, "dialog", "aria-labelledby")

      assert doc |> LazyHTML.query("##{labelledby}") |> LazyHTML.text() == "Delete this thing?"
    end

    test "renders the body" do
      assert render_dialog() |> LazyHTML.query("dialog p") |> LazyHTML.text() =~
               "It goes away for good."
    end

    test "Cancel comes first and is marked for the hook to focus" do
      doc = render_dialog()
      buttons = LazyHTML.query(doc, ".modal-action button")

      assert LazyHTML.attribute(buttons, "phx-click") == ["cancel_delete", "confirm_delete"]
      assert LazyHTML.attribute(buttons, "type") == ["button", "button"]

      assert attr_of(doc, "button[data-confirm-dialog-cancel]", "phx-click") == ["cancel_delete"]
    end

    test "the confirm button uses the given label and style" do
      doc = render_dialog(confirm_label: "Publish", confirm_class: "btn-warning")
      [class] = attr_of(doc, "button[phx-click=confirm_delete]", "class")

      assert class =~ "btn-warning"

      assert doc |> LazyHTML.query("button[phx-click=confirm_delete]") |> LazyHTML.text() =~
               "Publish"
    end

    test "clicking the backdrop cancels" do
      assert attr_of(render_dialog(), ".modal-backdrop", "phx-click") == ["cancel_delete"]
    end

    test "no publish dialog claims publishing can't be undone" do
      # You can still edit or delete after publishing; only returning to draft is gone.
      offenders =
        for path <- Path.wildcard("lib/revix_web/live/*.heex"),
            File.read!(path) =~ "Once published, this cannot be undone.",
            do: path

      assert offenders == []
    end

    test "every dialog in the web layer uses this component" do
      offenders =
        for path <- Path.wildcard("lib/revix_web/**/*.{ex,heex}"),
            path != "lib/revix_web/components/core_components.ex",
            File.read!(path) =~ "<dialog",
            do: path

      assert offenders == []
    end
  end

  describe "sheet_dialog/1" do
    defp render_sheet(attrs \\ []) do
      assigns =
        Map.merge(
          %{id: "composer", title: "Reply", on_close: "close", return_focus: "opener"},
          Map.new(attrs)
        )

      rendered_to_string(~H"""
      <RevixWeb.CoreComponents.sheet_dialog
        id={@id}
        title={@title}
        on_close={@on_close}
        return_focus={@return_focus}
      >
        <p id="sheet-body">Body</p>
      </RevixWeb.CoreComponents.sheet_dialog>
      """)
      |> LazyHTML.from_fragment()
    end

    defp sheet_attr(doc, selector, name),
      do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

    test "is a bottom sheet on phones and a centered modal from sm: up" do
      [class] = render_sheet() |> sheet_attr("dialog#composer", "class")
      assert class =~ "modal-bottom"
      assert class =~ "sm:modal-middle"
    end

    test "is labelled by its title and runs the dialog hook" do
      doc = render_sheet()

      assert sheet_attr(doc, "dialog", "aria-labelledby") == ["composer-title"]
      assert doc |> LazyHTML.query("#composer-title") |> LazyHTML.text() == "Reply"
      assert sheet_attr(doc, "dialog", "phx-hook") == ["ReplyDialog"]
      assert sheet_attr(doc, "dialog", "data-return-focus") == ["opener"]
    end

    test "closes from the close button and the backdrop" do
      doc = render_sheet()

      assert sheet_attr(doc, "#composer-close[data-dialog-close]", "phx-click") == ["close"]
      assert sheet_attr(doc, ".modal-backdrop", "phx-click") == ["close"]
    end

    test "renders its content" do
      assert render_sheet() |> LazyHTML.query("dialog #sheet-body") |> Enum.count() == 1
    end
  end

  describe "flash/1" do
    test "sits below the header so it doesn't cover the menu and theme controls" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <RevixWeb.CoreComponents.flash kind={:info}>Saved.</RevixWeb.CoreComponents.flash>
        """)

      [class] =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#flash-info")
        |> LazyHTML.attribute("class")

      classes = String.split(class)
      assert "toast-top" in classes
      assert "top-16" in classes
    end

    test "clicking it clears the flash on the server and hides it" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <RevixWeb.CoreComponents.flash kind={:error}>Oops.</RevixWeb.CoreComponents.flash>
        """)

      [click] =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#flash-error")
        |> LazyHTML.attribute("phx-click")

      assert [
               ["push", %{"event" => "lv:clear-flash", "value" => %{"key" => "error"}}],
               ["hide", hide]
             ] =
               Jason.decode!(click)

      assert hide["to"] == "#flash-error"
    end
  end
end
