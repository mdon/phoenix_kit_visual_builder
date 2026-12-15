defmodule PhoenixKitVisualBuilder.Web.EditorLive do
  @moduledoc """
  The builder: palette and layers on the left, the canvas in the middle,
  the inspector on the right.

  The server holds the document. Every change is a `PhoenixKitVisualBuilder.Tree`
  operation; the result is pushed to the canvas hook as rendered HTML and
  CSS (`vb:render`), which patches the canvas frame in place. The canvas
  hook reports clicks, drops, inline text edits and shortcuts back as
  events.

  History is a stack of whole documents (structurally shared, so cheap),
  capped at #{100} steps. Changes save themselves a moment after the last
  edit (`save_draft/4` with the revision the editor holds); a save refused
  as stale means the page changed in another tab, and the editor stops
  saving and says so instead of overwriting it.
  """

  use Phoenix.LiveView
  use Gettext, backend: PhoenixKitVisualBuilder.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias Phoenix.LiveView.JS
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitVisualBuilder.Breakpoints
  alias PhoenixKitVisualBuilder.Components
  alias PhoenixKitVisualBuilder.ContextMenu
  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Paths
  alias PhoenixKitVisualBuilder.Renderer
  alias PhoenixKitVisualBuilder.Schemas.Document
  alias PhoenixKitVisualBuilder.Style
  alias PhoenixKitVisualBuilder.StyleSchema
  alias PhoenixKitVisualBuilder.Templates
  alias PhoenixKitVisualBuilder.Tree

  @history_limit 100
  # A real page is a few hundred kilobytes at most; this keeps a hostile
  # demo visitor from making every render megabytes.
  @max_doc_bytes 1_500_000
  @autosave_ms 700
  @default_open ~w(layout flex grid flex_child grid_child spacing typography)

  # ── mount ───────────────────────────────────────────────────────────

  @impl true
  # A demo: the starter page in memory only. Nothing is read from or
  # written to the database, so it can be shown to anyone (a host mounts
  # it with the :demo live action, e.g. on its front page).
  def mount(_params, _session, %{assigns: %{live_action: :demo}} = socket) do
    tree = Templates.build("starter")

    doc = %Document{
      title: gettext("Visual Builder demo"),
      slug: "demo",
      kind: "page",
      draft: tree,
      draft_revision: 1
    }

    {:ok,
     socket
     |> assign(editor_assigns(doc))
     |> assign(demo: true, page_title: gettext("Visual Builder demo"))}
  end

  def mount(%{"uuid" => uuid}, _session, socket) do
    case Documents.get_document(uuid) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, gettext("That page does not exist."))
         |> push_navigate(to: Paths.index())}

      doc ->
        # So terminate/2 runs when the tab closes or the user navigates
        # away, and can save an edit still inside the autosave delay.
        if connected?(socket), do: Process.flag(:trap_exit, true)

        {:ok,
         socket
         |> assign(editor_assigns(doc))
         |> assign(
           demo: false,
           page_title: gettext("Edit %{title}", title: doc.title),
           page_heading: doc.title,
           page_section: gettext("Visual Builder"),
           page_section_path: Paths.index()
         )}
    end
  end

  defp editor_assigns(doc) do
    [
      doc: doc,
      tree: doc.draft,
      revision: doc.draft_revision,
      past: [],
      future: [],
      selected: doc.draft["root"]["id"],
      breakpoint: Breakpoints.base(),
      panel: "canvas",
      tab: "style",
      open_groups: MapSet.new(@default_open),
      save_state: :saved,
      save_ref: nil,
      style_error: nil,
      style_clipboard: nil,
      value_clipboard: nil,
      meta_form: to_form(Documents.change_meta(doc), as: :meta),
      new_var: %{"name" => "", "value" => ""},
      var_error: nil,
      palette: Components.palette(doc.kind)
    ]
  end

  defp actor(socket), do: Scope.user_uuid(socket.assigns[:phoenix_kit_current_scope])

  # ── canvas sync ─────────────────────────────────────────────────────

  defp push_render(socket) do
    %{html: html, css: css} = Renderer.render(socket.assigns.tree, target: :editor)

    push_event(socket, "vb:render", %{
      html: html,
      css: css,
      selected: socket.assigns.selected
    })
  end

  defp push_select(socket), do: push_event(socket, "vb:select", %{id: socket.assigns.selected})

  # Applies a tree operation result: records history, re-renders the
  # canvas, schedules the save.
  defp apply_change(socket, {:ok, tree}),
    do: apply_change(socket, {:ok, tree, socket.assigns.selected})

  defp apply_change(socket, {:ok, tree, selected}) do
    cond do
      tree == socket.assigns.tree ->
        assign(socket, style_error: nil)

      too_large?(tree, socket.assigns.tree) ->
        put_flash(socket, :error, gettext("The page is too large for this change."))

      true ->
        socket
        |> assign(
          past:
            Enum.take(
              [{socket.assigns.tree, socket.assigns.selected} | socket.assigns.past],
              @history_limit
            ),
          future: [],
          tree: tree,
          selected: selected,
          style_error: nil
        )
        |> schedule_save()
        |> push_render()
    end
  end

  defp apply_change(socket, {:error, reason}) do
    put_flash(socket, :error, reason)
  end

  defp schedule_save(%{assigns: %{demo: true}} = socket), do: socket
  defp schedule_save(%{assigns: %{save_state: :conflict}} = socket), do: socket

  defp schedule_save(socket) do
    ref = make_ref()
    Process.send_after(self(), {:autosave, ref}, @autosave_ms)
    assign(socket, save_state: :unsaved, save_ref: ref)
  end

  @impl true
  def handle_info({:autosave, ref}, %{assigns: %{save_ref: ref}} = socket),
    do: {:noreply, save_now(socket)}

  def handle_info({:autosave, _stale_ref}, socket), do: {:noreply, socket}
  def handle_info({:EXIT, _pid, _reason}, socket), do: {:noreply, socket}

  @impl true
  def terminate(_reason, socket) do
    if socket.assigns[:save_state] == :unsaved, do: save_now(socket)
    :ok
  end

  defp save_now(%{assigns: %{demo: true}} = socket), do: socket

  defp save_now(%{assigns: %{save_state: state}} = socket) when state in [:saved, :conflict],
    do: socket

  defp save_now(socket) do
    %{doc: doc, tree: tree, revision: revision} = socket.assigns

    case Documents.save_draft(doc.uuid, tree, revision, actor(socket)) do
      {:ok, revision} ->
        assign(socket, revision: revision, save_state: :saved, save_ref: nil)

      {:error, :stale} ->
        assign(socket, save_state: :conflict, save_ref: nil)

      {:error, :not_found} ->
        socket
        |> put_flash(:error, gettext("This page was deleted."))
        |> push_navigate(to: Paths.index())
    end
  end

  @storage_events ~w(save reload overwrite publish meta meta_validate)

  def handle_event(event, _params, %{assigns: %{demo: true}} = socket)
      when event in @storage_events,
      do: {:noreply, socket}

  def handle_event("demo_reset", _params, %{assigns: %{demo: true}} = socket) do
    tree = Templates.build("starter")

    {:noreply,
     socket
     |> assign(tree: tree, past: [], future: [], selected: tree["root"]["id"], style_error: nil)
     |> push_render()}
  end

  # ── events: canvas ──────────────────────────────────────────────────

  @impl true
  def handle_event("canvas_ready", _params, socket) do
    # After a reconnect the hook may still show another screen size: the
    # server's breakpoint is the one edits go to.
    {:noreply,
     socket
     |> push_event("vb:breakpoint", %{bp: socket.assigns.breakpoint})
     |> push_render()}
  end

  def handle_event("select", %{"id" => id}, socket) do
    if Tree.find(socket.assigns.tree, id) do
      tab = if socket.assigns.tab == "page", do: "style", else: socket.assigns.tab
      {:noreply, socket |> assign(selected: id, tab: tab, style_error: nil) |> push_select()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_parent", _params, socket) do
    case Tree.parent(socket.assigns.tree, socket.assigns.selected) do
      nil ->
        {:noreply, socket}

      parent ->
        {:noreply, socket |> assign(selected: parent["id"], style_error: nil) |> push_select()}
    end
  end

  def handle_event("drop", %{"target" => target, "position" => pos} = params, socket) do
    position = position(pos)
    tree = socket.assigns.tree

    result =
      case params do
        %{"source" => "new", "type" => type} when position != nil ->
          Tree.insert(tree, type, target, position)

        %{"source" => "node", "id" => id} when position != nil ->
          with {:ok, tree} <- Tree.move(tree, id, target, position), do: {:ok, tree, id}

        _ ->
          {:error, gettext("That cannot be dropped there.")}
      end

    {:noreply, apply_change(socket, result)}
  end

  def handle_event("panel", %{"panel" => panel}, socket) when panel in ~w(elements canvas edit) do
    {:noreply, assign(socket, panel: panel)}
  end

  def handle_event("add", %{"type" => type}, socket) do
    # Click instead of drag: into the selected container, else after the
    # selected node.
    %{tree: tree, selected: selected} = socket.assigns
    node = Tree.find(tree, selected) || tree["root"]

    result =
      if Components.accepts?(node["type"], type) do
        Tree.insert(tree, type, node["id"], :inside)
      else
        Tree.insert(tree, type, node["id"], :after)
      end

    # On a narrow screen, show where it landed.
    {:noreply, socket |> apply_change(result) |> assign(panel: "canvas")}
  end

  def handle_event("text_edit", %{"id" => id, "text" => text}, socket) when is_binary(text) do
    with %{"type" => type} <- Tree.find(socket.assigns.tree, id),
         mod when not is_nil(mod) <- Components.get(type),
         prop when is_binary(prop) <- mod.text_prop() do
      {:noreply, apply_change(socket, Tree.put_props(socket.assigns.tree, id, %{prop => text}))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("delete", params, socket) do
    id = params["id"] || socket.assigns.selected
    tree = socket.assigns.tree
    parent = Tree.parent(tree, id)

    root_id = tree["root"]["id"]

    # Delete with the page selected: nothing to do, nothing to say.
    case if(id == root_id, do: :root, else: Tree.delete(tree, id)) do
      :root ->
        {:noreply, socket}

      {:ok, new_tree} ->
        {:noreply,
         apply_change(socket, {:ok, new_tree, (parent && parent["id"]) || tree["root"]["id"]})}

      error ->
        {:noreply, apply_change(socket, error)}
    end
  end

  def handle_event("duplicate", params, socket) do
    id = params["id"] || socket.assigns.selected
    tree = socket.assigns.tree

    if id == tree["root"]["id"],
      do: {:noreply, socket},
      else: {:noreply, apply_change(socket, Tree.duplicate(tree, id))}
  end

  def handle_event("undo", _params, socket) do
    case socket.assigns.past do
      [] ->
        {:noreply, socket}

      [{previous, selected} | rest] ->
        {:noreply,
         socket
         |> assign(
           past: rest,
           future: [{socket.assigns.tree, socket.assigns.selected} | socket.assigns.future],
           tree: previous,
           selected: keep_selection(previous, selected),
           style_error: nil
         )
         |> schedule_save()
         |> push_render()}
    end
  end

  def handle_event("redo", _params, socket) do
    case socket.assigns.future do
      [] ->
        {:noreply, socket}

      [{next, selected} | rest] ->
        {:noreply,
         socket
         |> assign(
           future: rest,
           past: [{socket.assigns.tree, socket.assigns.selected} | socket.assigns.past],
           tree: next,
           selected: keep_selection(next, selected),
           style_error: nil
         )
         |> schedule_save()
         |> push_render()}
    end
  end

  # Copy: the node goes to the browser's storage (so it pastes into another
  # page too); paste sends it back and it is checked like anything stored.
  def handle_event("copy", _params, socket) do
    case Tree.find(socket.assigns.tree, socket.assigns.selected) do
      %{"type" => "root"} ->
        {:noreply, socket}

      nil ->
        {:noreply, socket}

      node ->
        {:noreply,
         socket
         |> push_event("vb:clipboard", %{node: node})
         |> put_flash(:info, gettext("Copied."))}
    end
  end

  def handle_event("paste", %{"node" => node}, socket) when is_map(node) do
    tree = socket.assigns.tree
    target = Tree.find(tree, socket.assigns.selected) || tree["root"]
    type = if is_binary(node["type"]), do: node["type"], else: "div"
    position = if Components.accepts?(target["type"], type), do: :inside, else: :after

    {:noreply, apply_change(socket, Tree.insert_node(tree, node, target["id"], position))}
  end

  def handle_event("paste", _params, socket), do: {:noreply, socket}

  # ── events: right-click menus ───────────────────────────────────────

  # The menu for what was right-clicked. An element is selected first, so the
  # inspector follows; the reply carries the menu for the hook to draw.
  def handle_event("menu_open", %{"target" => target} = params, socket) when is_map(target) do
    socket =
      case target do
        %{"surface" => "node", "id" => id} when is_binary(id) ->
          if id != socket.assigns.selected and Tree.find(socket.assigns.tree, id),
            do: socket |> assign(selected: id, style_error: nil) |> push_select(),
            else: socket

        _ ->
          socket
      end

    state = %{
      tree: socket.assigns.tree,
      selected: socket.assigns.selected,
      breakpoint: socket.assigns.breakpoint,
      has_clipboard: params["has_clipboard"] == true,
      style_clipboard: socket.assigns.style_clipboard,
      value_clipboard: socket.assigns.value_clipboard,
      can_undo: socket.assigns.past != [],
      can_redo: socket.assigns.future != []
    }

    menu = ContextMenu.build(state, target)
    {:reply, %{menu: menu, id: socket.assigns.selected, bp: socket.assigns.breakpoint}, socket}
  end

  def handle_event("menu_open", _params, socket), do: {:reply, %{menu: nil}, socket}

  # A menu choice. It names its element and the screen size it was opened
  # for, so neither a changed selection nor a switched breakpoint can send
  # it somewhere else.
  def handle_event("menu_run", %{"id" => id, "bp" => bp, "action" => action} = params, socket)
      when is_binary(id) and is_binary(action) do
    args = if is_map(params["args"]), do: params["args"], else: %{}
    tree = socket.assigns.tree

    cond do
      bp != socket.assigns.breakpoint ->
        {:noreply,
         put_flash(socket, :error, gettext("The screen size changed. Open the menu again."))}

      Tree.find(tree, id) == nil ->
        {:noreply, put_flash(socket, :error, gettext("That element is gone."))}

      true ->
        case ContextMenu.run(tree, id, bp, action, args) do
          :editor -> menu_editor_action(socket, id, action, args, params)
          result -> {:noreply, apply_change(socket, result)}
        end
    end
  end

  def handle_event("menu_run", _params, socket), do: {:noreply, socket}

  # ── events: chrome ──────────────────────────────────────────────────

  def handle_event("breakpoint", %{"bp" => bp}, socket) do
    if Breakpoints.valid?(bp) do
      {:noreply,
       socket
       |> assign(breakpoint: bp, style_error: nil)
       |> push_event("vb:breakpoint", %{bp: bp})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("tab", %{"tab" => tab}, socket) when tab in ~w(content style page) do
    {:noreply, assign(socket, tab: tab)}
  end

  def handle_event("toggle_group", %{"group" => key}, socket)
      when is_binary(key) and byte_size(key) <= 40 do
    groups = socket.assigns.open_groups
    known? = Enum.any?(StyleSchema.groups(), &(&1.key == key))

    groups =
      cond do
        not known? -> groups
        MapSet.member?(groups, key) -> MapSet.delete(groups, key)
        true -> MapSet.put(groups, key)
      end

    {:noreply, assign(socket, open_groups: groups)}
  end

  def handle_event("save", _params, socket), do: {:noreply, save_now(socket)}

  # Enter in an inspector field: the change already arrived through phx-change.
  def handle_event("noop", _params, socket), do: {:noreply, socket}

  def handle_event("reload", _params, socket) do
    {:noreply, push_navigate(socket, to: Paths.edit(socket.assigns.doc.uuid))}
  end

  def handle_event("overwrite", _params, %{assigns: %{save_state: state}} = socket)
      when state != :conflict,
      do: {:noreply, socket}

  def handle_event("overwrite", _params, socket) do
    case Documents.get_document(socket.assigns.doc.uuid) do
      nil ->
        {:noreply, push_navigate(socket, to: Paths.index())}

      current ->
        {:noreply,
         socket
         |> assign(revision: current.draft_revision, save_state: :unsaved)
         |> save_now()}
    end
  end

  def handle_event("publish", _params, socket) do
    socket = save_now(socket)

    case socket.assigns.save_state do
      :saved ->
        case Documents.publish(socket.assigns.doc.uuid, socket.assigns.revision, actor(socket)) do
          {:ok, doc} ->
            {:noreply, socket |> assign(doc: doc) |> put_flash(:info, gettext("Published."))}

          {:error, :stale} ->
            {:noreply, assign(socket, save_state: :conflict)}

          {:error, :not_found} ->
            {:noreply, push_navigate(socket, to: Paths.index())}
        end

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Save the page before publishing."))}
    end
  end

  # ── events: inspector ───────────────────────────────────────────────

  def handle_event("props", %{"_target" => ["props", key]} = params, socket) do
    value = get_in(params, ["props", key])
    id = socket.assigns.selected
    {:noreply, apply_change(socket, Tree.put_props(socket.assigns.tree, id, %{key => value}))}
  end

  def handle_event("props", _params, socket), do: {:noreply, socket}

  def handle_event("style", %{"_target" => [field, prop]} = params, socket)
      when field in ["style", "pick"] do
    set_style(socket, prop, get_in(params, [field, prop]))
  end

  def handle_event("style", _params, socket), do: {:noreply, socket}

  def handle_event("style_set", %{"prop" => prop} = params, socket) do
    set_style(socket, prop, Map.get(params, "value", ""))
  end

  def handle_event("style_reset", %{"prop" => prop}, socket) do
    props =
      case Enum.find(all_controls(), &(&1.prop == prop)) do
        %{} -> [prop | StyleSchema.covers(prop)]
        _ -> [prop]
      end

    %{tree: tree, selected: id, breakpoint: bp} = socket.assigns

    result =
      Enum.reduce_while(props, {:ok, tree}, fn p, {:ok, tree} ->
        case Tree.put_style(tree, id, bp, p, nil) do
          {:ok, tree} -> {:cont, {:ok, tree}}
          error -> {:halt, error}
        end
      end)

    {:noreply, apply_change(socket, result)}
  end

  def handle_event("copy_styles", _params, socket) do
    node = Tree.find(socket.assigns.tree, socket.assigns.selected)
    decls = get_in(node, ["styles", socket.assigns.breakpoint]) || %{}

    {:noreply,
     socket
     |> assign(style_clipboard: %{bp: socket.assigns.breakpoint, decls: decls})
     |> put_flash(:info, gettext("Styles copied."))}
  end

  def handle_event("paste_styles", _params, socket) do
    case socket.assigns.style_clipboard do
      nil ->
        {:noreply, socket}

      %{decls: decls} ->
        %{tree: tree, selected: id, breakpoint: bp} = socket.assigns
        {:noreply, apply_change(socket, Tree.replace_styles(tree, id, bp, decls))}
    end
  end

  def handle_event("clear_styles", _params, socket) do
    %{tree: tree, selected: id, breakpoint: bp} = socket.assigns
    {:noreply, apply_change(socket, Tree.replace_styles(tree, id, bp, %{}))}
  end

  def handle_event("var_change", %{"var" => params}, socket) when is_map(params) do
    # Only text goes back into the form.
    clean = fn v -> if is_binary(v), do: String.slice(v, 0, 400), else: "" end

    {:noreply,
     assign(socket,
       new_var: %{"name" => clean.(params["name"]), "value" => clean.(params["value"])}
     )}
  end

  def handle_event("var_add", %{"var" => %{"name" => name, "value" => value}}, socket)
      when is_binary(name) and is_binary(value) do
    name = name |> String.trim() |> String.trim_leading("--vb-") |> String.trim_leading("--")

    case Tree.put_var(socket.assigns.tree, name, value) do
      {:ok, tree} ->
        {:noreply,
         socket
         |> assign(new_var: %{"name" => "", "value" => ""}, var_error: nil)
         |> apply_change({:ok, tree})}

      {:error, reason} ->
        {:noreply, assign(socket, var_error: reason)}
    end
  end

  def handle_event("var_edit", %{"_target" => ["vars", name]} = params, socket) do
    value = get_in(params, ["vars", name])

    case Tree.put_var(socket.assigns.tree, name, value) do
      {:ok, tree} -> {:noreply, socket |> assign(var_error: nil) |> apply_change({:ok, tree})}
      {:error, reason} -> {:noreply, assign(socket, var_error: reason)}
    end
  end

  def handle_event("var_edit", _params, socket), do: {:noreply, socket}

  def handle_event("var_delete", %{"name" => name}, socket) do
    {:noreply, apply_change(socket, Tree.put_var(socket.assigns.tree, name, nil))}
  end

  def handle_event("meta_validate", %{"meta" => params}, socket) when is_map(params) do
    changeset =
      socket.assigns.doc
      |> Documents.change_meta(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, meta_form: to_form(changeset, as: :meta))}
  end

  def handle_event("meta", %{"meta" => params}, socket) when is_map(params) do
    case Documents.update_meta(socket.assigns.doc, params, actor(socket)) do
      {:ok, doc} ->
        {:noreply,
         socket
         |> assign(
           doc: %{
             socket.assigns.doc
             | title: doc.title,
               slug: doc.slug,
               description: doc.description
           },
           page_heading: doc.title,
           page_title: gettext("Edit %{title}", title: doc.title),
           meta_form: to_form(Documents.change_meta(doc), as: :meta)
         )
         |> put_flash(:info, gettext("Page settings saved."))}

      {:error, changeset} ->
        {:noreply,
         assign(socket, meta_form: to_form(Map.put(changeset, :action, :validate), as: :meta))}
    end
  end

  # A malformed or unknown event leaves the editor as it is.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp set_style(socket, prop, value) do
    %{tree: tree, selected: id, breakpoint: bp} = socket.assigns

    case Tree.put_style(tree, id, bp, prop, value) do
      {:ok, tree} -> {:noreply, apply_change(socket, {:ok, tree})}
      {:error, reason} -> {:noreply, assign(socket, style_error: {prop, reason})}
    end
  end

  # Menu actions that need more than the tree.
  defp menu_editor_action(socket, id, "copy", _args, _params) do
    case Tree.find(socket.assigns.tree, id) do
      %{"type" => "root"} ->
        {:noreply, socket}

      node ->
        {:noreply,
         socket
         |> push_event("vb:clipboard", %{node: node})
         |> put_flash(:info, gettext("Copied."))}
    end
  end

  defp menu_editor_action(socket, id, "cut", _args, _params) do
    tree = socket.assigns.tree

    case Tree.find(tree, id) do
      %{"type" => "root"} ->
        {:noreply, socket}

      node ->
        parent = Tree.parent(tree, id)

        result =
          with {:ok, tree} <- Tree.delete(tree, id), do: {:ok, tree, parent["id"]}

        {:noreply,
         socket
         |> push_event("vb:clipboard", %{node: node})
         |> apply_change(result)}
    end
  end

  defp menu_editor_action(socket, id, "paste", args, params) do
    with node when is_map(node) <- params["node"],
         {:ok, position} <- ContextMenu.position(args["position"]) do
      {:noreply, apply_change(socket, Tree.insert_node(socket.assigns.tree, node, id, position))}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Nothing to paste."))}
    end
  end

  defp menu_editor_action(socket, id, "palette_insert", args, _params) do
    with type when is_binary(type) <- args["type"],
         {:ok, position} <- ContextMenu.position(args["position"]) do
      {:noreply,
       socket
       |> apply_change(Tree.insert(socket.assigns.tree, type, id, position))
       |> assign(panel: "canvas")}
    else
      _ -> {:noreply, socket}
    end
  end

  defp menu_editor_action(socket, id, "edit_text", _args, _params) do
    {:noreply,
     socket
     |> assign(selected: id, panel: "canvas")
     |> push_select()
     |> push_event("vb:edit_text", %{id: id})}
  end

  defp menu_editor_action(socket, id, "copy_styles", _args, _params) do
    node = Tree.find(socket.assigns.tree, id)
    decls = get_in(node, ["styles", socket.assigns.breakpoint]) || %{}

    {:noreply,
     socket
     |> assign(style_clipboard: %{bp: socket.assigns.breakpoint, decls: decls})
     |> put_flash(:info, gettext("Styles copied."))}
  end

  defp menu_editor_action(socket, id, "paste_styles", _args, _params) do
    case socket.assigns.style_clipboard do
      %{decls: decls} ->
        %{tree: tree, breakpoint: bp} = socket.assigns
        {:noreply, apply_change(socket, Tree.replace_styles(tree, id, bp, decls))}

      _ ->
        {:noreply, socket}
    end
  end

  defp menu_editor_action(socket, id, "clear_styles", _args, _params) do
    %{tree: tree, breakpoint: bp} = socket.assigns
    {:noreply, apply_change(socket, Tree.replace_styles(tree, id, bp, %{}))}
  end

  defp menu_editor_action(socket, id, "copy_value", %{"prop" => prop}, _params) do
    node = Tree.find(socket.assigns.tree, id)

    case Style.effective(node["styles"] || %{}, socket.assigns.breakpoint)[prop] do
      nil ->
        {:noreply, socket}

      value ->
        {:noreply,
         socket
         |> assign(value_clipboard: %{prop: prop, value: value})
         |> put_flash(:info, gettext("Copied %{value}.", value: value))}
    end
  end

  defp menu_editor_action(socket, id, "paste_value", %{"prop" => prop}, _params) do
    case socket.assigns.value_clipboard do
      %{value: value} ->
        %{tree: tree, breakpoint: bp} = socket.assigns
        {:noreply, apply_change(socket, Tree.put_style(tree, id, bp, prop, value))}

      _ ->
        {:noreply, socket}
    end
  end

  defp menu_editor_action(socket, id, "inspect", args, _params) do
    group = args["group"]

    groups =
      if is_binary(group) and Enum.any?(StyleSchema.groups(), &(&1.key == group)),
        do: MapSet.put(socket.assigns.open_groups, group),
        else: socket.assigns.open_groups

    socket =
      socket
      |> assign(selected: id, tab: "style", panel: "edit", open_groups: groups)
      |> push_select()

    socket =
      if is_binary(args["prop"]) and StyleSchema.allowed_property?(args["prop"]),
        do: push_event(socket, "vb:focus_field", %{name: "style[#{args["prop"]}]"}),
        else: socket

    {:noreply, socket}
  end

  defp menu_editor_action(socket, _id, "page_settings", _args, _params) do
    {:noreply, assign(socket, tab: "page", panel: "edit")}
  end

  defp menu_editor_action(socket, _id, action, _args, _params) when action in ["undo", "redo"],
    do: handle_event(action, %{}, socket)

  defp menu_editor_action(socket, _id, _action, _args, _params), do: {:noreply, socket}

  # Changeset messages with their %{count} and the like filled in.
  defp field_errors(field), do: Enum.map(field.errors, &interpolate/1)

  defp interpolate({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end

  # Over the cap and bigger than before: a page stored before the cap (or
  # by the API) can still be made smaller.
  defp too_large?(tree, before) do
    size = :erlang.external_size(tree)
    size > @max_doc_bytes and size > :erlang.external_size(before)
  end

  # A border side that `border-width/style/color` changed in part has no
  # single declared value: the placeholder shows what the browser draws.
  defp side_source(styles, bp, "border", "border-" <> edge = prop) do
    with :unset <- Style.source(styles, bp, prop),
         {text, origin} <- ContextMenu.side_value(styles, bp, "border", edge) do
      {:inherited, if(origin == :own, do: bp, else: elem(origin, 1)), text}
    else
      nil -> :unset
      source -> source
    end
  end

  defp side_source(styles, bp, _shorthand, prop), do: Style.source(styles, bp, prop)

  defp keep_selection(tree, id), do: if(Tree.find(tree, id), do: id, else: tree["root"]["id"])

  defp position("before"), do: :before
  defp position("after"), do: :after
  defp position("inside"), do: :inside
  defp position(_), do: nil

  defp all_controls, do: Enum.flat_map(StyleSchema.groups(), & &1.controls)

  # ── render ──────────────────────────────────────────────────────────

  @impl true
  # The editor opens over the whole window, like other page builders; the
  # toolbar button swaps between that and a panel inside the admin layout.
  @fullscreen "fixed inset-0 z-[100] h-dvh"
  @windowed "border border-base-300 rounded-box h-[calc(100dvh_-_9rem)] min-h-[32rem]"

  def render(assigns) do
    selected = Tree.find(assigns.tree, assigns.selected) || assigns.tree["root"]
    parent = Tree.parent(assigns.tree, selected["id"])
    mod = Components.get(selected["type"])

    assigns =
      assign(assigns,
        node: selected,
        node_mod: mod,
        parent_node: parent,
        path: Tree.path(assigns.tree, selected["id"]),
        fullscreen: @fullscreen,
        windowed: @windowed
      )

    ~H"""
    <div
      id="vb-editor"
      phx-hook="VisualBuilderEditor"
      data-breakpoint={@breakpoint}
      data-frames={Jason.encode!(Map.new(Breakpoints.all(), &{&1.key, &1.frame}))}
      class={["vb-editor flex flex-col bg-base-200 overflow-hidden", @fullscreen]}
    >
      <.toolbar
        doc={@doc}
        breakpoint={@breakpoint}
        save_state={@save_state}
        can_undo={@past != []}
        can_redo={@future != []}
        revision={@revision}
        demo={@demo}
        fullscreen={@fullscreen}
        windowed={@windowed}
      />

      <%!-- Outside the admin there is no layout to show flash messages. --%>
      <div :if={@demo && Phoenix.Flash.get(@flash, :error)} class="toast toast-top toast-end z-[1000]">
        <div class="alert alert-error text-sm" phx-click="lv:clear-flash" phx-value-key="error" role="alert">
          {Phoenix.Flash.get(@flash, :error)}
        </div>
      </div>

      <div
        :if={@save_state == :conflict}
        class="alert alert-warning rounded-none py-2 text-sm"
        role="alert"
        id="vb-conflict"
      >
        <.icon name="hero-exclamation-triangle" class="w-5 h-5" />
        <span>
          {gettext("This page was changed somewhere else (another tab or person). Saving is paused so nothing gets overwritten.")}
        </span>
        <div class="flex gap-2">
          <button type="button" class="btn btn-sm" phx-click="reload">
            {gettext("Load their version")}
          </button>
          <button
            type="button"
            class="btn btn-sm btn-warning"
            phx-click="overwrite"
            data-confirm={gettext("Replace the other version with yours?")}
          >
            {gettext("Keep mine")}
          </button>
        </div>
      </div>

      <div class="flex flex-1 min-h-0">
        <%!-- On narrow screens one panel shows at a time (the tab bar below
             picks it); from lg up all three sit side by side. --%>
        <aside class={[
          "w-full lg:w-60 shrink-0 bg-base-100 lg:border-e border-base-300 flex-col min-h-0 lg:flex",
          if(@panel == "elements", do: "flex", else: "hidden")
        ]}>
          <.palette palette={@palette} />
          <.layers root={@tree["root"]} selected={@node["id"]} />
        </aside>

        <main class={["flex-1 min-w-0 flex-col lg:flex", if(@panel == "canvas", do: "flex", else: "hidden")]}>
          <.breadcrumb path={@path} tree={@tree} />
          <%!-- The hook sizes the frame: each device at its real width,
               scaled down to fit when the space is narrower. --%>
          <div class="flex-1 min-h-0 overflow-hidden bg-base-300/60 p-1 sm:p-3" id="vb-canvas-area">
            <div id="vb-frame-wrap" phx-update="ignore" class="h-full mx-auto bg-white shadow-sm overflow-hidden">
              <iframe id="vb-canvas" title={gettext("Canvas")} class="block border-0 w-full h-full origin-top-left">
              </iframe>
            </div>
          </div>
        </main>

        <aside
          class={[
            "w-full lg:w-80 shrink-0 bg-base-100 lg:border-s border-base-300 flex-col min-h-0 lg:flex",
            if(@panel == "edit", do: "flex", else: "hidden")
          ]}
          id="vb-inspector"
        >
          <div role="tablist" class="tabs tabs-border shrink-0 px-2 pt-1">
            <button
              :for={{key, label} <- [{"content", gettext("Content")}, {"style", gettext("Style")}, {"page", gettext("Page")}]}
              type="button"
              role="tab"
              class={["tab", @tab == key && "tab-active"]}
              phx-click="tab"
              phx-value-tab={key}
              aria-selected={to_string(@tab == key)}
            >
              {label}
            </button>
          </div>
          <div class="flex-1 min-h-0 overflow-y-auto">
            <.node_header :if={@tab != "page"} node={@node} mod={@node_mod} />
            <.content_tab :if={@tab == "content"} node={@node} mod={@node_mod} />
            <.style_tab
              :if={@tab == "style"}
              node={@node}
              parent={@parent_node}
              breakpoint={@breakpoint}
              open_groups={@open_groups}
              style_error={@style_error}
              style_clipboard={@style_clipboard}
            />
            <.page_tab
              :if={@tab == "page"}
              demo={@demo}
              doc={@doc}
              meta_form={@meta_form}
              vars={@tree["vars"] || %{}}
              new_var={@new_var}
              var_error={@var_error}
            />
          </div>
        </aside>
      </div>

      <nav class="lg:hidden flex shrink-0 border-t border-base-300 bg-base-100" aria-label={gettext("Panels")} id="vb-panels">
        <button
          :for={
            {key, icon, label} <- [
              {"elements", "hero-squares-plus", gettext("Elements")},
              {"canvas", "hero-eye", gettext("Canvas")},
              {"edit", "hero-adjustments-horizontal", gettext("Edit")}
            ]
          }
          type="button"
          class={[
            "flex-1 flex flex-col items-center gap-0.5 py-1.5 text-xs",
            if(@panel == key, do: "text-primary font-semibold", else: "text-base-content/70")
          ]}
          phx-click="panel"
          phx-value-panel={key}
          aria-pressed={to_string(@panel == key)}
        >
          <.icon name={icon} class="w-5 h-5" />
          {label}
        </button>
      </nav>
    </div>
    """
  end

  # ── toolbar ─────────────────────────────────────────────────────────

  attr(:doc, :any, required: true)
  attr(:breakpoint, :string, required: true)
  attr(:save_state, :atom, required: true)
  attr(:can_undo, :boolean, required: true)
  attr(:can_redo, :boolean, required: true)
  attr(:revision, :integer, required: true)
  attr(:demo, :boolean, required: true)
  attr(:fullscreen, :string, required: true)
  attr(:windowed, :string, required: true)

  defp toolbar(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-1 sm:gap-2 px-2 sm:px-3 py-1.5 sm:py-2 bg-base-100 border-b border-base-300">
      <.link :if={not @demo} navigate={Paths.index()} class="btn btn-ghost btn-sm btn-square" aria-label={gettext("All pages")}>
        <.icon name="hero-arrow-left" class="w-4 h-4" />
      </.link>
      <span class="hidden sm:inline font-semibold truncate max-w-[16rem]" title={@doc.title}>{@doc.title}</span>

      <div class="join sm:ms-2" role="group" aria-label={gettext("Screen size")}>
        <button
          :for={bp <- Breakpoints.all()}
          type="button"
          class={["btn btn-sm join-item", if(@breakpoint == bp.key, do: "btn-primary", else: "btn-ghost")]}
          phx-click="breakpoint"
          phx-value-bp={bp.key}
          title={breakpoint_title(bp)}
          aria-pressed={to_string(@breakpoint == bp.key)}
        >
          <.icon name={bp.icon} class="w-4 h-4" />
          <span class="hidden xl:inline">{bp.label}</span>
        </button>
      </div>

      <div class="join">
        <button
          type="button"
          class="btn btn-ghost btn-sm join-item"
          phx-click="undo"
          disabled={not @can_undo}
          title={gettext("Undo (Ctrl+Z)")}
          aria-label={gettext("Undo")}
        >
          <.icon name="hero-arrow-uturn-left" class="w-4 h-4" />
        </button>
        <button
          type="button"
          class="btn btn-ghost btn-sm join-item"
          phx-click="redo"
          disabled={not @can_redo}
          title={gettext("Redo (Ctrl+Shift+Z)")}
          aria-label={gettext("Redo")}
        >
          <.icon name="hero-arrow-uturn-right" class="w-4 h-4" />
        </button>
      </div>

      <span :if={@demo} class="badge badge-info badge-sm" id="vb-demo-badge" title={gettext("Demo · nothing is saved")}>
        <span class="sm:hidden">{gettext("Demo")}</span>
        <span class="hidden sm:inline">{gettext("Demo · nothing is saved")}</span>
      </span>
      <span :if={not @demo} class="text-xs text-base-content/70 flex items-center gap-1" id="vb-save-state" aria-live="polite">
        <%= case @save_state do %>
          <% :saved -> %>
            <.icon name="hero-check-circle" class="w-4 h-4 text-success" /> {gettext("Saved")}
          <% :unsaved -> %>
            <.icon name="hero-arrow-path" class="w-4 h-4 animate-spin" /> {gettext("Saving…")}
          <% :conflict -> %>
            <.icon name="hero-exclamation-triangle" class="w-4 h-4 text-warning" /> {gettext("Not saved")}
        <% end %>
      </span>

      <div class="ms-auto flex items-center gap-2">
        <button
          :if={@demo}
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="demo_reset"
          data-confirm={gettext("Start over from the example page?")}
          aria-label={gettext("Reset")}
        >
          <.icon name="hero-arrow-path" class="w-4 h-4" />
          <span class="hidden sm:inline">{gettext("Reset")}</span>
        </button>
        <span :if={not @demo} class="text-xs hidden lg:inline">
          <%= cond do %>
            <% is_nil(@doc.published) -> %>
              <span class="badge badge-ghost badge-sm">{gettext("Not published")}</span>
            <% @doc.published_revision == @revision -> %>
              <span class="badge badge-success badge-sm">{gettext("Published")}</span>
            <% true -> %>
              <span class="badge badge-warning badge-sm">{gettext("Unpublished changes")}</span>
          <% end %>
        </span>
        <a
          :if={not @demo}
          href={Paths.preview(@doc.uuid)}
          target="_blank"
          class="btn btn-ghost btn-sm"
          title={gettext("Open the draft as a full page")}
        >
          <.icon name="hero-eye" class="w-4 h-4" />
          <span class="hidden lg:inline">{gettext("Preview")}</span>
        </a>
        <a
          :if={@doc.published && not @demo}
          href={Paths.page(@doc.slug)}
          target="_blank"
          class="btn btn-ghost btn-sm"
          title={gettext("Open the published page")}
        >
          <.icon name="hero-arrow-top-right-on-square" class="w-4 h-4" />
          <span class="hidden lg:inline">{gettext("View")}</span>
        </a>
        <button
          type="button"
          class="btn btn-ghost btn-sm btn-square"
          id="vb-fullscreen"
          phx-click={JS.toggle_class(@fullscreen <> " " <> @windowed, to: "#vb-editor")}
          title={gettext("Full screen")}
          aria-label={gettext("Full screen")}
        >
          <.icon name="hero-arrows-pointing-out" class="w-4 h-4" />
        </button>
        <button
          :if={not @demo}
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="publish"
          id="vb-publish"
          disabled={@save_state == :conflict or (@doc.published_revision == @revision and @save_state == :saved)}
        >
          <.icon name="hero-rocket-launch" class="w-4 h-4" /> {gettext("Publish")}
        </button>
      </div>
    </div>
    """
  end

  defp breakpoint_title(%{max_width: nil, label: label}), do: label

  defp breakpoint_title(%{max_width: width, label: label}),
    do: gettext("%{label} (%{width}px and narrower)", label: label, width: width)

  # ── left panel ──────────────────────────────────────────────────────

  attr(:palette, :list, required: true)

  defp palette(assigns) do
    ~H"""
    <div class="p-3 border-b border-base-300 shrink-0">
      <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60 mb-2">
        {gettext("Add")}
      </div>
      <div :for={{category, mods} <- @palette} class="mb-2 last:mb-0">
        <div class="text-[11px] text-base-content/50 mb-1">{category}</div>
        <div class="grid grid-cols-3 gap-1.5">
          <button
            :for={mod <- mods}
            type="button"
            class="flex flex-col items-center gap-1 rounded-box border border-base-300 bg-base-100 hover:border-primary hover:bg-primary/5 p-2 text-[11px] cursor-grab active:cursor-grabbing select-none touch-none"
            data-vb-drag="new"
            data-vb-type={mod.type()}
            data-vb-label={mod.label()}
            phx-click="add"
            phx-value-type={mod.type()}
            title={gettext("Drag onto the canvas, or click to add")}
          >
            <.icon name={mod.icon()} class="w-5 h-5" />
            <span class="truncate max-w-full">{mod.label()}</span>
          </button>
        </div>
      </div>
    </div>
    """
  end

  attr(:root, :map, required: true)
  attr(:selected, :string, required: true)

  defp layers(assigns) do
    ~H"""
    <div class="flex-1 min-h-0 overflow-y-auto p-2" id="vb-layers">
      <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60 mb-1 px-1">
        {gettext("Layers")}
      </div>
      <ul class="text-sm" role="tree">
        <.layer node={@root} selected={@selected} />
      </ul>
    </div>
    """
  end

  attr(:node, :map, required: true)
  attr(:selected, :string, required: true)

  defp layer(assigns) do
    ~H"""
    <li role="treeitem" aria-selected={to_string(@node["id"] == @selected)} id={"vb-layer-#{@node["id"]}"}>
      <div
        data-vb-layer-id={@node["id"]}
        data-vb-container={Components.container?(@node["type"]) && "true"}
        class={[
          "flex items-center gap-1.5 rounded px-1.5 py-1 cursor-pointer select-none",
          if(@node["id"] == @selected, do: "bg-primary text-primary-content", else: "hover:bg-base-200")
        ]}
        phx-click="select"
        phx-value-id={@node["id"]}
      >
        <span
          :if={@node["type"] != "root"}
          class="cursor-grab opacity-50 hover:opacity-100 touch-none"
          data-vb-drag="node"
          data-vb-id={@node["id"]}
          data-vb-label={layer_label(@node)}
          aria-hidden="true"
        >
          <.icon name="hero-bars-2" class="w-3.5 h-3.5" />
        </span>
        <.icon name={layer_icon(@node)} class="w-4 h-4 shrink-0 opacity-80" />
        <span class="truncate">{layer_label(@node)}</span>
        <span
          :if={(@node["hidden"] || []) != []}
          class="ms-auto shrink-0 opacity-60"
          title={
            gettext("Hidden on %{bps}",
              bps: Enum.map_join(@node["hidden"], ", ", &Breakpoints.get(&1).label)
            )
          }
        >
          <.icon name="hero-eye-slash" class="w-3.5 h-3.5" />
        </span>
      </div>
      <ul :if={@node["children"] != []} role="group" class="ps-3.5">
        <.layer :for={child <- @node["children"]} node={child} selected={@selected} />
      </ul>
    </li>
    """
  end

  defp layer_icon(node) do
    case Components.get(node["type"]) do
      nil -> "hero-question-mark-circle"
      mod -> mod.icon()
    end
  end

  defp layer_label(node) do
    case Components.get(node["type"]) do
      nil -> node["type"]
      mod -> mod.label() <> layer_detail(node, mod)
    end
  end

  # A hint after the label: the node's text, else its tag when not a div.
  defp layer_detail(node, mod) do
    text = if prop = mod.text_prop(), do: node["props"][prop]
    tag = node["props"]["tag"] || node["props"]["level"]

    cond do
      is_binary(text) and text != "" -> " · " <> String.slice(text, 0, 28)
      tag not in [nil, "div"] -> " · " <> tag
      true -> ""
    end
  end

  attr(:path, :list, required: true)
  attr(:tree, :map, required: true)

  defp breadcrumb(assigns) do
    ~H"""
    <div class="flex items-center gap-2 px-3 py-1 text-xs bg-base-100 border-b border-base-300">
      <nav class="flex items-center gap-1 min-w-0 flex-1 overflow-x-auto whitespace-nowrap" aria-label={gettext("Selected element")}>
        <%= for {id, index} <- Enum.with_index(@path) do %>
          <span :if={index > 0} class="opacity-40">/</span>
          <button type="button" class="link link-hover" phx-click="select" phx-value-id={id} data-vb-node-id={id}>
            {crumb_label(@tree, id)}
          </button>
        <% end %>
      </nav>
      <%!-- Filled by the hook: the canvas width and zoom. --%>
      <span id="vb-zoom" phx-update="ignore" class="shrink-0 tabular-nums text-base-content/60"></span>
    </div>
    """
  end

  defp crumb_label(tree, id) do
    node = Tree.find(tree, id)
    mod = node && Components.get(node["type"])

    cond do
      node == nil -> ""
      mod == nil -> node["type"]
      node["props"]["tag"] in [nil, "div"] -> mod.label()
      true -> node["props"]["tag"]
    end
  end

  # ── inspector ───────────────────────────────────────────────────────

  attr(:node, :map, required: true)
  attr(:mod, :any, required: true)

  defp node_header(assigns) do
    ~H"""
    <div class="flex items-center gap-2 px-3 py-2 border-b border-base-300 bg-base-200/50">
      <.icon name={(@mod && @mod.icon()) || "hero-question-mark-circle"} class="w-4 h-4" />
      <span class="font-medium text-sm">{(@mod && @mod.label()) || @node["type"]}</span>
      <div :if={@node["type"] != "root"} class="ms-auto flex gap-1">
        <button type="button" class="btn btn-ghost btn-xs btn-square" phx-click="select_parent" title={gettext("Select parent (Esc)")} aria-label={gettext("Select parent")}>
          <.icon name="hero-arrow-up" class="w-3.5 h-3.5" />
        </button>
        <button type="button" class="btn btn-ghost btn-xs btn-square" phx-click="duplicate" title={gettext("Duplicate (Ctrl+D)")} aria-label={gettext("Duplicate")}>
          <.icon name="hero-document-duplicate" class="w-3.5 h-3.5" />
        </button>
        <button type="button" class="btn btn-ghost btn-xs btn-square text-error" phx-click="delete" title={gettext("Delete (Del)")} aria-label={gettext("Delete")}>
          <.icon name="hero-trash" class="w-3.5 h-3.5" />
        </button>
      </div>
    </div>
    """
  end

  attr(:node, :map, required: true)
  attr(:mod, :any, required: true)

  defp content_tab(assigns) do
    assigns = assign(assigns, fields: (assigns.mod && assigns.mod.prop_fields()) || [])

    ~H"""
    <div class="p-3">
      <p :if={@fields == []} class="text-sm text-base-content/70">
        {gettext("This element has no content settings. Use the Style tab.")}
      </p>
      <form :if={@fields != []} id={"vb-props-#{@node["id"]}"} phx-change="props" class="flex flex-col gap-3" phx-submit="noop">
        <label :for={field <- @fields} class="flex flex-col gap-1">
          <span class="text-xs font-medium">{field.label}</span>
          <%= case field.kind do %>
            <% :select -> %>
              <span class="select select-sm w-full">
                <select name={"props[#{field.key}]"}>
                  <option :for={{label, value} <- field.options} value={value} selected={@node["props"][field.key] == value}>
                    {label}
                  </option>
                </select>
              </span>
            <% :textarea -> %>
              <textarea name={"props[#{field.key}]"} class="textarea textarea-sm w-full" rows="4" phx-debounce="400">{@node["props"][field.key]}</textarea>
            <% _ -> %>
              <input type="text" name={"props[#{field.key}]"} value={@node["props"][field.key]} class="input input-sm w-full" phx-debounce="400" />
          <% end %>
        </label>
        <p :if={@mod && @mod.text_prop()} class="text-xs text-base-content/60">
          {gettext("Tip: double-click the text on the canvas to edit it in place.")}
        </p>
      </form>
    </div>
    """
  end

  attr(:node, :map, required: true)
  attr(:parent, :any, required: true)
  attr(:breakpoint, :string, required: true)
  attr(:open_groups, :any, required: true)
  attr(:style_error, :any, required: true)
  attr(:style_clipboard, :any, required: true)

  # For the hover previews: a value saved here keeps this screen size's own
  # narrower declarations after it (`Style.declarations/1` order), so the
  # preview of each property appends the ones it covers, in that order:
  # %{"padding" => [["padding-top", "8px"]]}.
  defp preview_keep(own) do
    own
    |> Enum.sort_by(fn {prop, _} -> Style.order(prop) end)
    |> Enum.flat_map(fn {prop, value} ->
      for wider <- StyleSchema.covering(prop), Style.order(wider) < Style.order(prop) do
        {wider, [prop, value]}
      end
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Jason.encode!()
  end

  defp style_tab(assigns) do
    bp = assigns.breakpoint
    styles = assigns.node["styles"]
    own = Style.effective(styles, bp)

    parent_effective =
      if assigns.parent, do: Style.effective(assigns.parent["styles"], bp), else: %{}

    groups = Enum.filter(StyleSchema.groups(), &StyleSchema.visible?(&1, own, parent_effective))

    assigns =
      assign(assigns,
        styles: styles,
        groups: groups,
        bp_info: Breakpoints.get(bp),
        own_count: map_size(Map.get(styles, bp, %{})),
        preview_keep: preview_keep(Map.get(styles, bp, %{})),
        preview_own:
          styles
          |> Map.get(bp, %{})
          |> Enum.sort_by(fn {prop, _} -> Style.order(prop) end)
          |> Enum.map(fn {prop, value} -> [prop, value] end)
          |> Jason.encode!()
      )

    ~H"""
    <div>
      <div class="px-3 py-2 text-xs flex items-center gap-2 border-b border-base-300">
        <.icon name={@bp_info.icon} class="w-4 h-4" />
        <span>
          <%= if @bp_info.max_width do %>
            {gettext("Editing %{label}: overrides Desktop at %{width}px and narrower.", label: @bp_info.label, width: @bp_info.max_width)}
          <% else %>
            {gettext("Editing Desktop: applies to every screen unless overridden.")}
          <% end %>
        </span>
      </div>
      <div class="px-3 py-2 flex flex-wrap gap-1 border-b border-base-300">
        <button type="button" class="btn btn-ghost btn-xs" phx-click="copy_styles" disabled={@own_count == 0}>
          <.icon name="hero-clipboard-document" class="w-3.5 h-3.5" /> {gettext("Copy styles")}
        </button>
        <button type="button" class="btn btn-ghost btn-xs" phx-click="paste_styles" disabled={is_nil(@style_clipboard)}>
          <.icon name="hero-clipboard" class="w-3.5 h-3.5" /> {gettext("Paste")}
        </button>
        <button type="button" class="btn btn-ghost btn-xs" phx-click="clear_styles" disabled={@own_count == 0} data-confirm={gettext("Clear every style of this element at this screen size?")}>
          <.icon name="hero-x-mark" class="w-3.5 h-3.5" /> {gettext("Clear")}
        </button>
      </div>
      <form
        id={"vb-style-#{@node["id"]}-#{@breakpoint}"}
        phx-change="style"
        phx-submit="noop"
        data-vb-keep={@preview_keep}
        data-vb-own={@preview_own}
        data-vb-no-change={gettext("No visible change on this element")}
      >
        <section :for={group <- @groups} class="border-b border-base-300">
          <button
            type="button"
            class="w-full flex items-center justify-between px-3 py-2 text-sm font-medium hover:bg-base-200"
            phx-click="toggle_group"
            phx-value-group={group.key}
            aria-expanded={to_string(MapSet.member?(@open_groups, group.key))}
          >
            {group.label}
            <.icon name={if MapSet.member?(@open_groups, group.key), do: "hero-chevron-up", else: "hero-chevron-down"} class="w-4 h-4 opacity-60" />
          </button>
          <div :if={MapSet.member?(@open_groups, group.key)} class="px-3 pb-3 flex flex-col gap-2">
            <.control
              :for={control <- group.controls}
              control={control}
              styles={@styles}
              breakpoint={@breakpoint}
              group={group.key}
              error={@style_error}
            />
          </div>
        </section>
      </form>
    </div>
    """
  end

  # Clicking the option already set here clears it; any other sets it.
  # (The button's own `value`, not phx-value-value: LiveView sends a
  # clicked element's value and it would override the phx-value.)
  defp choice_value({:own, option}, option), do: ""
  defp choice_value(_source, option), do: option

  attr(:control, :map, required: true)
  attr(:styles, :map, required: true)
  attr(:breakpoint, :string, required: true)
  attr(:group, :string, required: true)
  attr(:error, :any, required: true)

  defp control(%{control: %{kind: :box}} = assigns) do
    control = assigns.control
    [top, right, bottom, left] = control.sides

    assigns =
      assign(assigns,
        all: Style.source(assigns.styles, assigns.breakpoint, control.prop),
        sides: %{
          top: {top, side_source(assigns.styles, assigns.breakpoint, control.prop, top)},
          right: {right, side_source(assigns.styles, assigns.breakpoint, control.prop, right)},
          bottom: {bottom, side_source(assigns.styles, assigns.breakpoint, control.prop, bottom)},
          left: {left, side_source(assigns.styles, assigns.breakpoint, control.prop, left)}
        },
        list_id: "vb-dl-#{assigns.group}-#{control.prop}",
        own?:
          Enum.any?([control.prop | control.sides], fn p ->
            match?({:own, _}, Style.source(assigns.styles, assigns.breakpoint, p))
          end)
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <.control_label prop={@control.prop} own?={@own?} error={@error} />
      <datalist id={@list_id}>
        <option :for={preset <- @control.presets} value={preset}></option>
      </datalist>
      <input
        type="text"
        name={"style[#{@control.prop}]"}
        value={own_value(@all)}
        placeholder={placeholder(@all, if(@control[:corners], do: gettext("all corners"), else: gettext("all sides")))}
        list={@list_id}
        class="input input-xs w-full"
        phx-debounce="400"
        aria-label={@control.prop}
      />
      <div :if={@control[:corners]} class="grid grid-cols-2 gap-1 items-center">
        <.side side={@sides.top} list_id={@list_id} />
        <.side side={@sides.right} list_id={@list_id} />
        <.side side={@sides.left} list_id={@list_id} />
        <.side side={@sides.bottom} list_id={@list_id} />
      </div>
      <div :if={!@control[:corners]} class="grid grid-cols-3 gap-1 items-center">
        <span></span>
        <.side side={@sides.top} list_id={@list_id} />
        <span></span>
        <.side side={@sides.left} list_id={@list_id} />
        <span class="text-[10px] text-center text-base-content/50">{@control.prop}</span>
        <.side side={@sides.right} list_id={@list_id} />
        <span></span>
        <.side side={@sides.bottom} list_id={@list_id} />
        <span></span>
      </div>
    </div>
    """
  end

  defp control(%{control: %{kind: :choice}} = assigns) do
    assigns =
      assign(assigns,
        source: Style.source(assigns.styles, assigns.breakpoint, assigns.control.prop)
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <.control_label prop={@control.prop} own?={match?({:own, _}, @source)} error={@error} />
      <div class="flex flex-wrap gap-1" role="group" aria-label={@control.prop}>
        <button
          :for={option <- @control.options}
          type="button"
          class={["btn btn-xs", choice_class(@source, option)]}
          phx-click="style_set"
          phx-value-prop={@control.prop}
          value={choice_value(@source, option)}
          aria-pressed={to_string(current_value(@source) == option)}
        >
          {option}
        </button>
      </div>
    </div>
    """
  end

  defp control(%{control: %{kind: :select}} = assigns) do
    assigns =
      assign(assigns,
        source: Style.source(assigns.styles, assigns.breakpoint, assigns.control.prop)
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <.control_label prop={@control.prop} own?={match?({:own, _}, @source)} error={@error} />
      <span class="select select-xs w-full">
        <select name={"style[#{@control.prop}]"} aria-label={@control.prop}>
          <option value="">{placeholder(@source, "—")}</option>
          <option :for={option <- @control.options} value={option} selected={own_value(@source) == option}>
            {option}
          </option>
        </select>
      </span>
    </div>
    """
  end

  defp control(%{control: %{kind: :color}} = assigns) do
    source = Style.source(assigns.styles, assigns.breakpoint, assigns.control.prop)
    assigns = assign(assigns, source: source, hex: hex(current_value(source)))

    ~H"""
    <div class="flex flex-col gap-1">
      <.control_label prop={@control.prop} own?={match?({:own, _}, @source)} error={@error} />
      <div class="flex gap-1 items-center">
        <input
          type="color"
          name={"pick[#{@control.prop}]"}
          value={@hex}
          class="w-8 h-6 p-0 border border-base-300 rounded cursor-pointer bg-transparent"
          aria-label={gettext("Pick %{prop}", prop: @control.prop)}
        />
        <input
          type="text"
          name={"style[#{@control.prop}]"}
          value={own_value(@source)}
          placeholder={placeholder(@source, "")}
          class="input input-xs flex-1 min-w-0"
          phx-debounce="400"
          aria-label={@control.prop}
        />
      </div>
    </div>
    """
  end

  defp control(assigns) do
    assigns =
      assign(assigns,
        source: Style.source(assigns.styles, assigns.breakpoint, assigns.control.prop),
        list_id: "vb-dl-#{assigns.group}-#{assigns.control.prop}"
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <.control_label prop={@control.prop} own?={match?({:own, _}, @source)} error={@error} />
      <datalist :if={Map.get(@control, :presets, []) != []} id={@list_id}>
        <option :for={preset <- @control.presets} value={preset}></option>
      </datalist>
      <%= if @control.kind == :textarea do %>
        <textarea
          name={"style[#{@control.prop}]"}
          placeholder={placeholder(@source, ~s("header header" "aside main"))}
          class="textarea textarea-xs w-full font-mono"
          rows="3"
          phx-debounce="600"
          aria-label={@control.prop}
        >{own_value(@source)}</textarea>
      <% else %>
        <input
          type="text"
          name={"style[#{@control.prop}]"}
          value={own_value(@source)}
          placeholder={placeholder(@source, "")}
          list={Map.get(@control, :presets, []) != [] && @list_id}
          class="input input-xs w-full"
          phx-debounce="400"
          aria-label={@control.prop}
        />
      <% end %>
    </div>
    """
  end

  attr(:side, :any, required: true)
  attr(:list_id, :string, required: true)

  defp side(assigns) do
    {prop, source} = assigns.side
    assigns = assign(assigns, prop: prop, source: source)

    ~H"""
    <input
      type="text"
      name={"style[#{@prop}]"}
      value={own_value(@source)}
      placeholder={placeholder(@source, "–")}
      list={@list_id}
      class={["input input-xs w-full text-center px-1", match?({:own, _}, @source) && "input-primary"]}
      phx-debounce="400"
      aria-label={@prop}
      title={@prop}
    />
    """
  end

  attr(:prop, :string, required: true)
  attr(:own?, :boolean, required: true)
  attr(:error, :any, required: true)

  defp control_label(assigns) do
    ~H"""
    <div class="flex items-center gap-1 text-xs">
      <span
        class={["font-mono", @own? && "text-primary font-semibold"]}
        data-vb-prop={@prop}
        title={gettext("Right-click for options")}
      >
        {@prop}
      </span>
      <button
        :if={@own?}
        type="button"
        class="btn btn-ghost btn-xs btn-square h-4 min-h-4 w-4"
        phx-click="style_reset"
        phx-value-prop={@prop}
        title={gettext("Remove this value at this screen size")}
        aria-label={gettext("Reset %{prop}", prop: @prop)}
      >
        <.icon name="hero-x-mark" class="w-3 h-3" />
      </button>
      <span :if={error_for(@error, @prop)} class="text-error ms-auto" role="alert">{error_for(@error, @prop)}</span>
    </div>
    """
  end

  defp error_for({prop, message}, prop), do: message
  defp error_for(_error, _prop), do: nil

  defp own_value({:own, value}), do: value
  defp own_value(_), do: ""

  defp current_value({:own, value}), do: value
  defp current_value({:inherited, _bp, value}), do: value
  defp current_value(:unset), do: nil

  defp placeholder({:inherited, bp, value}, _default) do
    label = (Breakpoints.get(bp) || %{label: bp}).label
    "#{value} (#{label})"
  end

  defp placeholder(_source, default), do: default

  defp choice_class({:own, value}, value), do: "btn-primary"
  defp choice_class({:inherited, _bp, value}, value), do: "btn-outline btn-primary"
  defp choice_class(_source, _option), do: "btn-ghost border border-base-300"

  defp hex("#" <> rest = value) when byte_size(rest) == 6, do: String.downcase(value)

  defp hex("#" <> <<r, g, b>>), do: String.downcase(<<?#, r, r, g, g, b, b>>)
  defp hex(_value), do: "#000000"

  # ── page tab ────────────────────────────────────────────────────────

  attr(:demo, :boolean, required: true)
  attr(:doc, :any, required: true)
  attr(:meta_form, :any, required: true)
  attr(:vars, :map, required: true)
  attr(:new_var, :map, required: true)
  attr(:var_error, :any, required: true)

  defp page_tab(assigns) do
    ~H"""
    <div class="p-3 flex flex-col gap-5">
      <.form :if={not @demo} for={@meta_form} id="vb-meta" phx-change="meta_validate" phx-submit="meta" class="flex flex-col gap-3">
        <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60">{gettext("Page")}</div>
        <label class="flex flex-col gap-1">
          <span class="text-xs font-medium">{gettext("Title")}</span>
          <input type="text" name={@meta_form[:title].name} value={@meta_form[:title].value} class="input input-sm w-full" phx-debounce="600" />
          <span :for={msg <- field_errors(@meta_form[:title])} class="text-error text-xs">{msg}</span>
        </label>
        <label class="flex flex-col gap-1">
          <span class="text-xs font-medium">{gettext("Address")}</span>
          <span class="flex items-center gap-1 text-xs">
            <span class="text-base-content/60">/pages/</span>
            <input type="text" name={@meta_form[:slug].name} value={@meta_form[:slug].value} class="input input-sm w-full" phx-debounce="800" />
          </span>
          <span :for={msg <- field_errors(@meta_form[:slug])} class="text-error text-xs">{msg}</span>
        </label>
        <label class="flex flex-col gap-1">
          <span class="text-xs font-medium">{gettext("Description (for search engines)")}</span>
          <textarea name={@meta_form[:description].name} class="textarea textarea-sm w-full" rows="3" phx-debounce="600">{@meta_form[:description].value}</textarea>
          <span :for={msg <- field_errors(@meta_form[:description])} class="text-error text-xs">{msg}</span>
        </label>
        <p
          :if={@doc.published && @meta_form[:slug].value not in [nil, @doc.slug]}
          class="text-xs text-warning"
        >
          {gettext("Saving moves the live page to the new address; the old one stops working.")}
        </p>
        <button type="submit" class="btn btn-sm btn-outline self-start">{gettext("Save page settings")}</button>
      </.form>

      <div class="flex flex-col gap-2">
        <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60">{gettext("Variables")}</div>
        <p class="text-xs text-base-content/70">
          {gettext("Reuse a value anywhere as var(--vb-name): change it here and every element using it follows.")}
        </p>
        <form :if={@vars != %{}} id="vb-vars" phx-change="var_edit" class="flex flex-col gap-1" phx-submit="noop">
          <div :for={{name, value} <- Enum.sort(@vars)} class="flex items-center gap-1">
            <code class="text-[11px] w-28 truncate" title={"var(--vb-#{name})"}>--vb-{name}</code>
            <input type="text" name={"vars[#{name}]"} value={value} class="input input-xs flex-1 min-w-0" phx-debounce="500" aria-label={name} />
            <button type="button" class="btn btn-ghost btn-xs btn-square" phx-click="var_delete" phx-value-name={name} aria-label={gettext("Remove %{name}", name: name)}>
              <.icon name="hero-x-mark" class="w-3.5 h-3.5" />
            </button>
          </div>
        </form>
        <form id="vb-var-new" phx-change="var_change" phx-submit="var_add" class="flex items-center gap-1">
          <input type="text" name="var[name]" value={@new_var["name"]} placeholder={gettext("name")} class="input input-xs w-28" aria-label={gettext("New variable name")} />
          <input type="text" name="var[value]" value={@new_var["value"]} placeholder={gettext("value")} class="input input-xs flex-1 min-w-0" aria-label={gettext("New variable value")} />
          <button type="submit" class="btn btn-ghost btn-xs btn-square" aria-label={gettext("Add variable")}>
            <.icon name="hero-plus" class="w-3.5 h-3.5" />
          </button>
        </form>
        <span :if={@var_error} class="text-error text-xs" role="alert">{@var_error}</span>
      </div>

      <div class="flex flex-col gap-1 text-xs text-base-content/70">
        <div class="text-xs font-semibold uppercase tracking-wide text-base-content/60">{gettext("Keyboard")}</div>
        <span>{gettext("Del: delete · Ctrl+D: duplicate · Ctrl+C / Ctrl+V: copy and paste an element · Ctrl+Z / Ctrl+Shift+Z: undo and redo · Esc: select the parent · Ctrl+S: save now")}</span>
      </div>
    </div>
    """
  end
end
