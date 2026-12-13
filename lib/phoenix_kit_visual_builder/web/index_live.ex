defmodule PhoenixKitVisualBuilder.Web.IndexLive do
  @moduledoc """
  The list of built pages: create one (from a template), open the editor,
  see what is published, choose the front page, delete.
  """

  use Phoenix.LiveView
  use Gettext, backend: PhoenixKitVisualBuilder.Gettext

  import PhoenixKitWeb.Components.Core.EmptyState, only: [empty_state: 1]
  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Paths
  alias PhoenixKitVisualBuilder.Templates

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Visual Builder"),
       page_subtitle:
         gettext("Build pages from components, lay them out with Grid and Flexbox, publish them."),
       templates: Templates.list(),
       show_new: false,
       auto_slug: ""
     )
     |> assign_new_form(%{"template" => "starter"})
     |> load()}
  end

  defp load(socket) do
    assign(socket,
      documents: Documents.list_documents(),
      front_page_uuid: Documents.front_page_uuid()
    )
  end

  defp assign_new_form(socket, params) do
    changeset = Documents.change_new(params)

    assign(socket,
      new_form: to_form(changeset, as: :document),
      new_template: params["template"] || "starter"
    )
  end

  defp actor(socket), do: Scope.user_uuid(socket.assigns[:phoenix_kit_current_scope])

  @impl true
  def handle_event("toggle_new", _params, socket) do
    {:noreply, assign(socket, show_new: not socket.assigns.show_new)}
  end

  def handle_event("validate_new", %{"document" => params}, socket) when is_map(params) do
    # The address follows the title until it is edited by hand.
    auto = Documents.slugify(params["title"] || "")

    params =
      if params["slug"] in [nil, "", socket.assigns.auto_slug],
        do: Map.put(params, "slug", auto),
        else: params

    socket = assign(socket, auto_slug: auto)

    changeset =
      params
      |> Documents.change_new()
      |> Map.put(:action, :validate)

    {:noreply,
     assign(socket, new_form: to_form(changeset, as: :document), new_template: params["template"])}
  end

  def handle_event("create", %{"document" => params}, socket) when is_map(params) do
    case Documents.create_document(params, actor(socket)) do
      {:ok, doc} ->
        {:noreply, push_navigate(socket, to: Paths.edit(doc.uuid))}

      {:error, changeset} ->
        {:noreply, assign(socket, new_form: to_form(changeset, as: :document), show_new: true)}
    end
  end

  def handle_event("set_front", %{"uuid" => uuid}, socket) do
    case Documents.get_document(uuid) do
      %{published: nil} ->
        {:noreply,
         put_flash(socket, :error, gettext("Publish the page before making it the front page."))}

      %{kind: "page"} ->
        {:noreply,
         socket
         |> settings_result(Documents.set_front_page(uuid), gettext("Front page set."))
         |> load()}

      _ ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("clear_front", _params, socket) do
    {:noreply,
     socket
     |> settings_result(
       Documents.set_front_page(nil),
       gettext("The site's own front page is back.")
     )
     |> load()}
  end

  def handle_event("delete", %{"uuid" => uuid}, socket) do
    case Documents.get_document(uuid) do
      nil ->
        {:noreply, load(socket)}

      doc ->
        case Documents.delete_document(doc, actor(socket)) do
          {:ok, _} ->
            {:noreply, socket |> put_flash(:info, gettext("Page deleted.")) |> load()}

          {:error, _} ->
            {:noreply,
             socket |> put_flash(:error, gettext("Could not delete the page.")) |> load()}
        end
    end
  end

  # Anything else (a malformed event) is ignored.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp settings_result(socket, :ok, message), do: put_flash(socket, :info, message)

  defp settings_result(socket, {:error, _}, _message),
    do: put_flash(socket, :error, gettext("The setting could not be saved."))

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-6 px-4 py-6">
      <div class="flex flex-wrap items-center gap-3">
        <button type="button" class="btn btn-primary btn-sm" phx-click="toggle_new" id="vb-new-toggle">
          <.icon name="hero-plus" class="w-4 h-4" /> {gettext("New page")}
        </button>
        <span :if={@front_page_uuid} class="text-sm text-base-content/70 flex items-center gap-2">
          <.icon name="hero-home" class="w-4 h-4" />
          {gettext("The front page is served by the builder.")}
          <button type="button" class="link link-hover" phx-click="clear_front" id="vb-clear-front">
            {gettext("Use the site's own")}
          </button>
        </span>
      </div>

      <.form
        :if={@show_new}
        for={@new_form}
        id="vb-new-form"
        phx-change="validate_new"
        phx-submit="create"
        class="card bg-base-200 p-4 flex flex-col gap-4 max-w-2xl"
      >
        <div class="grid gap-4 sm:grid-cols-2">
          <label class="flex flex-col gap-1">
            <span class="text-sm font-medium">{gettext("Title")}</span>
            <input
              type="text"
              name={@new_form[:title].name}
              value={@new_form[:title].value}
              class="input input-sm w-full"
              required
              autofocus
              phx-debounce="200"
            />
            <.field_errors field={@new_form[:title]} />
          </label>
          <label class="flex flex-col gap-1">
            <span class="text-sm font-medium">{gettext("Address")}</span>
            <span class="flex items-center gap-1 text-sm">
              <span class="text-base-content/60">/pages/</span>
              <input
                type="text"
                name={@new_form[:slug].name}
                value={@new_form[:slug].value}
                class="input input-sm w-full"
                phx-debounce="200"
              />
            </span>
            <.field_errors field={@new_form[:slug]} />
          </label>
        </div>
        <fieldset class="flex flex-col gap-2">
          <legend class="text-sm font-medium mb-1">{gettext("Start from")}</legend>
          <div class="grid gap-2 sm:grid-cols-2">
            <label
              :for={{key, label, description} <- @templates}
              class={[
                "flex gap-3 items-start rounded-box border p-3 cursor-pointer",
                if(@new_template == key, do: "border-primary bg-primary/5", else: "border-base-300")
              ]}
            >
              <input
                type="radio"
                name="document[template]"
                value={key}
                checked={@new_template == key}
                class="radio radio-sm radio-primary mt-0.5"
              />
              <span class="flex flex-col">
                <span class="font-medium text-sm">{label}</span>
                <span class="text-xs text-base-content/70">{description}</span>
              </span>
            </label>
          </div>
        </fieldset>
        <div class="flex gap-2">
          <button type="submit" class="btn btn-primary btn-sm">{gettext("Create and edit")}</button>
          <button type="button" class="btn btn-ghost btn-sm" phx-click="toggle_new">{gettext("Cancel")}</button>
        </div>
      </.form>

      <.empty_state
        :if={@documents == []}
        variant="card"
        icon="hero-paint-brush"
        title={gettext("No pages yet")}
        description={gettext("Create a page to open the builder.")}
      />

      <div :if={@documents != []} class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3" id="vb-documents">
        <div
          :for={doc <- @documents}
          id={"vb-doc-#{doc.uuid}"}
          class="card bg-base-100 border border-base-300 shadow-sm"
        >
          <div class="card-body p-4 gap-3">
            <div class="flex items-start justify-between gap-2 min-w-0">
              <div class="min-w-0">
                <.link navigate={Paths.edit(doc.uuid)} class="font-semibold text-lg link link-hover wrap-anywhere line-clamp-2">
                  {doc.title}
                </.link>
                <div class="text-xs text-base-content/60 truncate">/pages/{doc.slug}</div>
              </div>
              <span :if={doc.uuid == @front_page_uuid} class="badge badge-primary badge-sm shrink-0 gap-1">
                <.icon name="hero-home" class="w-3 h-3" /> {gettext("Front page")}
              </span>
            </div>
            <div class="flex flex-wrap gap-2 text-xs">
              <.status_badge doc={doc} />
            </div>
            <div class="flex flex-wrap gap-2 mt-1">
              <.link navigate={Paths.edit(doc.uuid)} class="btn btn-primary btn-sm">
                <.icon name="hero-pencil-square" class="w-4 h-4" /> {gettext("Edit")}
              </.link>
              <a :if={doc.published} href={Paths.page(doc.slug)} target="_blank" class="btn btn-ghost btn-sm">
                <.icon name="hero-arrow-top-right-on-square" class="w-4 h-4" /> {gettext("View")}
              </a>
              <button
                :if={doc.published && doc.uuid != @front_page_uuid}
                type="button"
                class="btn btn-ghost btn-sm"
                phx-click="set_front"
                phx-value-uuid={doc.uuid}
              >
                <.icon name="hero-home" class="w-4 h-4" /> {gettext("Make front page")}
              </button>
              <button
                type="button"
                class="btn btn-ghost btn-sm text-error ms-auto"
                phx-click="delete"
                phx-value-uuid={doc.uuid}
                data-confirm={gettext("Delete \"%{title}\"? This cannot be undone.", title: doc.title)}
                aria-label={gettext("Delete")}
              >
                <.icon name="hero-trash" class="w-4 h-4" />
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr(:doc, :any, required: true)

  defp status_badge(assigns) do
    ~H"""
    <%= cond do %>
      <% is_nil(@doc.published) -> %>
        <span class="badge badge-ghost badge-sm">{gettext("Draft, not published")}</span>
      <% @doc.published_revision == @doc.draft_revision -> %>
        <span class="badge badge-success badge-sm">{gettext("Published")}</span>
      <% true -> %>
        <span class="badge badge-warning badge-sm">{gettext("Published, unpublished changes")}</span>
    <% end %>
    """
  end

  defp error_text({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end

  attr(:field, Phoenix.HTML.FormField, required: true)

  defp field_errors(assigns) do
    ~H"""
    <span :for={error <- @field.errors} :if={used_input?(@field)} class="text-error text-xs">
      {error_text(error)}
    </span>
    """
  end
end
