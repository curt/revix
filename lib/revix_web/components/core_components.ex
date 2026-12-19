defmodule RevixWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The foundation for styling is Tailwind CSS, a utility-first CSS framework,
  augmented with daisyUI, a Tailwind CSS plugin that provides UI components
  and themes. Here are useful references:

    * [daisyUI](https://daisyui.com/docs/intro/) - a good place to get
      started and see the available components.

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Heroicons](https://heroicons.com) - see `icon/1` for usage.

    * [Phoenix.Component](https://hexdocs.pm/phoenix_live_view/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use Phoenix.Component
  use Gettext, backend: RevixWeb.Gettext

  alias Phoenix.HTML
  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} phx-mounted={show("#flash")}>Welcome Back!</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      data-flash
      role="alert"
      class="toast toast-top toast-end top-16 z-50"
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      {@rest}
    >
      <div class={[
        "alert w-80 sm:w-96 max-w-80 sm:max-w-96 text-wrap",
        @kind == :info && "alert-info",
        @kind == :error && "alert-error"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-5 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle" class="size-5 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button type="button" class="group self-start cursor-pointer" aria-label={gettext("close")}>
          <.icon name="hero-x-mark" class="size-5 opacity-40 group-hover:opacity-70" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders a toggle that shows or hides the password typed into the input with
  id `for`. `installPasswordReveal` in `password_reveal.js` handles the clicks.
  """
  attr :for, :string, required: true

  def password_reveal(assigns) do
    ~H"""
    <button
      type="button"
      class="btn btn-ghost btn-xs -mt-1 mb-2"
      data-password-reveal
      aria-controls={@for}
    >
      <span class="hero-eye size-4" data-password-reveal-icon aria-hidden="true"></span>
      <span data-password-reveal-label>{gettext("Show password")}</span>
    </button>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button>Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled type)
  attr :class, :any
  attr :variant, :string, values: ~w(primary)
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    variants = %{"primary" => "btn-primary", nil => "btn-primary btn-soft"}

    assigns =
      assign_new(assigns, :class, fn ->
        ["btn", Map.fetch!(variants, assigns[:variant])]
      end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  The Save as Draft / View / Publish submit row on new and draft entry forms.
  Each submits the form with `action` set to `draft`, `view` or `publish`.
  Labels never wrap inside a button; on a narrow screen the row wraps instead.
  """
  def draft_submit_buttons(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-2">
      <button
        type="submit"
        name="action"
        value="draft"
        class="btn btn-secondary flex-1 whitespace-nowrap"
      >
        {gettext("Save as Draft")}
      </button>
      <button type="submit" name="action" value="view" class="btn btn-ghost flex-1 whitespace-nowrap">
        {gettext("View")}
      </button>
      <button
        type="submit"
        name="action"
        value="publish"
        class="btn btn-primary flex-1 whitespace-nowrap"
        data-publish-trigger
      >
        {gettext("Publish…")}
      </button>
    </div>
    """
  end

  @doc """
  Renders a confirmation dialog for an action that can't be undone.

  The `ConfirmDialog` hook opens it with `showModal()`, so it traps focus and is
  announced, focuses Cancel first, turns Escape into a Cancel click, and
  returns focus to the button that opened it. `open` is ignored on patches,
  since LiveView would otherwise remove the attribute `showModal()` sets.

      <.confirm_dialog
        id="delete-checkin-modal"
        show={@pending_delete}
        title="Delete this check-in?"
        on_cancel="cancel_delete"
        on_confirm="confirm_delete"
        confirm_label="Delete"
        confirm_class="btn-error"
      >
        <p class="py-4">This cannot be undone.</p>
      </.confirm_dialog>
  """
  attr :id, :string, required: true
  attr :show, :boolean, required: true
  attr :title, :string, required: true
  attr :on_cancel, :string, required: true
  attr :on_confirm, :string, required: true
  attr :confirm_label, :string, required: true
  attr :confirm_class, :string, default: "btn-primary"
  attr :trigger_form, :string, default: nil
  attr :target, :any, default: nil, doc: "phx-target for the buttons, e.g. a component's @myself"

  attr :return_focus, :string,
    default: nil,
    doc: "selector to focus on close when the button that opened the dialog has gone"

  slot :inner_block, required: true

  def confirm_dialog(assigns) do
    ~H"""
    <dialog
      :if={@show}
      id={@id}
      class="modal"
      aria-labelledby={"#{@id}-title"}
      data-confirm-dialog-form={@trigger_form}
      data-confirm-dialog-return={@return_focus}
      phx-hook="ConfirmDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <div class="modal-box">
        <h3 id={"#{@id}-title"} class="font-bold text-lg">{@title}</h3>
        {render_slot(@inner_block)}
        <div class="modal-action">
          <button
            type="button"
            class="btn"
            phx-click={@on_cancel}
            phx-target={@target}
            data-confirm-dialog-cancel
          >
            {gettext("Cancel")}
          </button>
          <button
            type="button"
            class={["btn", @confirm_class]}
            phx-click={@on_confirm}
            phx-target={@target}
          >
            {@confirm_label}
          </button>
        </div>
      </div>
      <div class="modal-backdrop" phx-click={@on_cancel} phx-target={@target}></div>
    </dialog>
    """
  end

  @doc """
  Renders a dialog for writing: a bottom sheet on phones and a centered modal
  from `sm:` up, with a title and a close button.

  Render it only while it should be open. The `ReplyDialog` hook opens it as a
  modal, focuses the element marked `data-dialog-initial-focus`, turns Escape
  into a click on Close, and on removal returns focus to the element whose id
  is `return_focus`.
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :string, required: true
  attr :return_focus, :string, default: nil
  slot :inner_block, required: true

  def sheet_dialog(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="modal modal-bottom sm:modal-middle"
      aria-labelledby={"#{@id}-title"}
      data-return-focus={@return_focus}
      phx-hook="ReplyDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <div class="modal-box p-0 sm:max-w-xl">
        <div class="flex items-center justify-between px-4 py-2 border-b border-base-300">
          <h3 id={"#{@id}-title"} class="font-semibold">{@title}</h3>
          <button
            id={"#{@id}-close"}
            type="button"
            class="btn btn-ghost btn-sm btn-circle"
            phx-click={@on_close}
            aria-label={gettext("Close")}
            data-dialog-close
          >
            <.icon name="hero-x-mark" class="w-5 h-5" />
          </button>
        </div>
        {render_slot(@inner_block)}
      </div>
      <div class="modal-backdrop" phx-click={@on_close}></div>
    </dialog>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.

  ## Examples

  ```heex
  <.input field={@form[:email]} type="email" />
  <.input name="my-input" errors={["oh no!"]} />
  ```

  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  ```heex
  <.input field={@form[:user_type]} type="select" options={["Admin": "admin", "User": "user"]} />
  ```

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://hexdocs.pm/phoenix_html/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="fieldset mb-2">
      <label>
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <span class="label">
          <input
            type="checkbox"
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class={@class || "checkbox checkbox-sm"}
            {@rest}
          />{@label}
        </span>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <select
          id={@id}
          name={@name}
          class={[@class || "w-full select", @errors != [] && (@error_class || "select-error")]}
          multiple={@multiple}
          aria-invalid={@errors != [] && "true"}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Form.options_for_select(@options, @value)}
        </select>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "file"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <input
          type="file"
          name={@name}
          id={@id}
          class={[
            @class || "w-full file-input",
            @errors != [] && (@error_class || "file-input-error")
          ]}
          {@rest}
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <textarea
          id={@id}
          name={@name}
          class={[
            @class || "w-full textarea",
            @errors != [] && (@error_class || "textarea-error")
          ]}
          {@rest}
        >{Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="fieldset mb-2">
      <label>
        <span :if={@label} class="label mb-1">{@label}</span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Form.normalize_value(@type, @value)}
          class={[
            @class || "w-full input",
            @errors != [] && (@error_class || "input-error")
          ]}
          aria-invalid={@errors != [] && "true"}
          {@rest}
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  # Helper used by inputs to generate form errors
  defp error(assigns) do
    ~H"""
    <p class="mt-1.5 flex gap-2 items-center text-sm text-error">
      <.icon name="hero-exclamation-circle" class="size-5" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex items-center justify-between gap-6", "pb-4"]}>
      <div>
        <h1 class="text-lg font-semibold leading-8">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="text-sm text-base-content/70">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc "Renders the shared title and action row for a detail page."
  attr :title_class, :string, default: nil
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def detail_header(assigns) do
    ~H"""
    <header class="detail-header mb-4 flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
      <div class="min-w-0">
        <h1 class={[
          "text-3xl font-bold leading-tight wrap-break-word sm:text-4xl sm:leading-10",
          @title_class
        ]}>
          {render_slot(@inner_block)}
        </h1>
        <div :if={@subtitle != []} class="mt-2 text-sm text-base-content/70">
          {render_slot(@subtitle)}
        </div>
      </div>
      <div
        :if={@actions != []}
        class="detail-actions flex flex-wrap items-center gap-2 empty:hidden sm:max-w-1/2 sm:justify-end"
      >
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  @doc "Renders the primary creation link for a collection index."
  attr :href, :any, required: true
  slot :inner_block, required: true

  def collection_action(assigns) do
    ~H"""
    <.link href={@href} class="btn btn-primary btn-sm whitespace-nowrap">{render_slot(@inner_block)}</.link>
    """
  end

  @doc """
  Renders translated text whose `%{name}` placeholders hold markup, one
  `:part` per name, so a sentence stays one message translators can reorder.
  Whitespace around a part's markup is dropped.
  Bind each placeholder to itself to keep Gettext from interpolating it:

      <.sentence text={gettext("Already blocked (%{value}).", value: "%{value}")}>
        <:part name="value"><span class="font-mono">{@value}</span></:part>
      </.sentence>
  """
  attr :text, :string, required: true

  slot :part, required: true do
    attr :name, :string, required: true
  end

  def sentence(assigns) do
    assigns =
      assign(
        assigns,
        :pieces,
        ~r/%\{\w+\}/
        |> Regex.split(assigns.text, include_captures: true, trim: true)
        |> Enum.map(&sentence_piece(&1, assigns.part))
      )

    ~H"""
    <.sentence_text :for={piece <- @pieces} piece={piece} />
    """
  end

  defp sentence_piece("%{" <> _ = placeholder, parts),
    do: Enum.find(parts, placeholder, &("%{" <> &1.name <> "}" == placeholder))

  defp sentence_piece(text, _parts), do: text

  defp sentence_text(%{piece: text} = assigns) when is_binary(text), do: ~H"{@piece}"
  defp sentence_text(assigns), do: ~H"{trimmed(render_slot(@piece))}"

  # The formatter wraps a part's markup in whitespace, which would show as a
  # space before the punctuation that follows it.
  defp trimmed(rendered) do
    rendered
    |> HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
    |> String.trim()
    |> HTML.raw()
  end

  @doc "Indicates that a collection has no entries."
  slot :inner_block, required: true

  def collection_empty(assigns) do
    ~H"""
    <p class="collection-empty my-4 text-sm text-base-content/70">{render_slot(@inner_block)}</p>
    """
  end

  @doc """
  Renders a table with generic styling.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="id">{user.id}</:col>
        <:col :let={user} label="username">{user.username}</:col>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <table class="table table-zebra">
      <thead>
        <tr>
          <th :for={col <- @col}>{col[:label]}</th>
          <th :if={@action != []}>
            <span class="sr-only">{gettext("Actions")}</span>
          </th>
        </tr>
      </thead>
      <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
        <tr :for={row <- @rows} id={@row_id && @row_id.(row)}>
          <td
            :for={col <- @col}
            phx-click={@row_click && @row_click.(row)}
            class={@row_click && "hover:cursor-pointer"}
          >
            {render_slot(col, @row_item.(row))}
          </td>
          <td :if={@action != []} class="w-0 font-semibold">
            <div class="flex gap-4">
              <%= for action <- @action do %>
                {render_slot(action, @row_item.(row))}
              <% end %>
            </div>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  Renders a data list.

  ## Examples

      <.list>
        <:item title="Title">{@post.title}</:item>
        <:item title="Views">{@post.views}</:item>
      </.list>
  """
  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <ul class="list">
      <li :for={item <- @item} class="list-row">
        <div class="list-col-grow">
          <div class="font-bold">{item.title}</div>
          <div>{render_slot(item)}</div>
        </div>
      </li>
    </ul>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  attr :href, :string, default: nil
  attr :navigate, :string, default: nil
  attr :patch, :string, default: nil
  attr :icon, :string, required: true
  attr :icon_class, :string, default: "w-6 h-6"
  attr :rest, :global, include: ~w(rel)
  slot :inner_block, required: true

  def icon_link(assigns) do
    ~H"""
    <.link
      href={@href}
      navigate={@navigate}
      patch={@patch}
      class="btn btn-soft p-2 no-underline"
      {@rest}
    >
      {render_slot(@inner_block)} <.icon name={@icon} class={@icon_class} />
    </.link>
    """
  end

  attr :class, :string, default: nil
  attr :geo_url, :string, default: "?geo"

  attr :traces, :list,
    default: [],
    doc: """
    traces the map also draws, as `%{url, timezone, waypoints}`: the GPX
    file's URL, the zone to show its times in, and `%{id, place}` for each
    waypoint, with its linked place's URL or nil
    """

  def map(assigns) do
    ~H"""
    <div
      id="map"
      class={["rounded", @class]}
      data-geo-url={@geo_url}
      data-traces={@traces != [] && Jason.encode!(@traces)}
      phx-update="ignore"
    >
    </div>
    """
  end

  @doc "Shows the element matching `selector` with a short fade and slide."
  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  @doc "Hides the element matching `selector` with a short fade and slide."
  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(RevixWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(RevixWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  @doc """
  Renders a compact inline list: an optional `title` heading above the entries'
  slot content, laid out as spaced inline blocks that wrap naturally like text.

  Renders nothing when `entries` is empty.
  """
  slot :inner_block, required: true
  attr :title, :string, default: nil
  attr :entries, :list, default: []
  attr :class, :string, default: nil, doc: ~s(extra classes, e.g. "h-feed")
  attr :item_class, :string, default: nil, doc: ~s(extra classes for each entry, e.g. "h-entry")

  def inline_list(assigns) do
    ~H"""
    <div :if={@entries != []} class={["my-4 text-sm", @class]}>
      <h2 :if={@title} class="mt-0 mb-1 text-sm font-semibold text-base-content">{@title}</h2>
      <p class="leading-8">
        <span :for={entry <- @entries} class={["inline-block mr-4", @item_class]}>
          {render_slot(@inner_block, entry)}
        </span>
      </p>
    </div>
    """
  end
end
