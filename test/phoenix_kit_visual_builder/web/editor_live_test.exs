defmodule PhoenixKitVisualBuilder.Web.EditorLiveTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Tree

  setup %{conn: conn} do
    {:ok, doc} = Documents.create_document(%{"title" => "Edit me", "template" => "blank"})
    conn = put_test_scope(conn, fake_scope())
    {:ok, view, _html} = live(conn, "/admin/visual-builder/#{doc.uuid}/edit")
    {:ok, conn: conn, doc: doc, view: view, root: doc.draft["root"]["id"]}
  end

  defp tree(view), do: :sys.get_state(view.pid).socket.assigns.tree

  defp saved(doc) do
    # Let the autosave timer fire.
    Process.sleep(900)
    Documents.get_document(doc.uuid)
  end

  test "canvas_ready answers with the rendered document", %{view: view} do
    render_hook(view, "canvas_ready", %{})
    assert_push_event(view, "vb:render", %{html: html, css: css})
    assert html =~ "vb-doc"
    assert css =~ ".vb-doc"
  end

  test "drop a new element, move it, undo and redo; changes autosave", ctx do
    %{view: view, root: root, doc: doc} = ctx

    render_hook(view, "drop", %{
      "source" => "new",
      "type" => "div",
      "target" => root,
      "position" => "inside"
    })

    [div] = tree(view)["root"]["children"]

    render_hook(view, "drop", %{
      "source" => "new",
      "type" => "heading",
      "target" => root,
      "position" => "inside"
    })

    [_, heading] = tree(view)["root"]["children"]

    render_hook(view, "drop", %{
      "source" => "node",
      "id" => heading["id"],
      "target" => div["id"],
      "position" => "inside"
    })

    assert Tree.path(tree(view), heading["id"]) == [root, div["id"], heading["id"]]

    render_hook(view, "undo", %{})
    assert Tree.parent(tree(view), heading["id"])["id"] == root
    render_hook(view, "redo", %{})
    assert Tree.parent(tree(view), heading["id"])["id"] == div["id"]

    stored = saved(doc)
    assert stored.draft == tree(view)
    assert stored.draft_revision > 1
  end

  test "an impossible drop is refused with a message", %{view: view, root: root} do
    render_hook(view, "drop", %{
      "source" => "new",
      "type" => "paragraph",
      "target" => root,
      "position" => "inside"
    })

    [p] = tree(view)["root"]["children"]

    html =
      render_hook(view, "drop", %{
        "source" => "new",
        "type" => "div",
        "target" => p["id"],
        "position" => "inside"
      })

    assert html =~ "Paragraph cannot contain Div"
    assert length(tree(view)["root"]["children"]) == 1
  end

  test "inline text edit, duplicate and delete", %{view: view, root: root} do
    render_click(view, "add", %{"type" => "paragraph"})
    [p] = tree(view)["root"]["children"]

    render_hook(view, "text_edit", %{"id" => p["id"], "text" => "Hello\nworld"})
    assert Tree.find(tree(view), p["id"])["props"]["text"] == "Hello\nworld"

    render_hook(view, "select", %{"id" => p["id"]})
    render_hook(view, "duplicate", %{})
    assert length(tree(view)["root"]["children"]) == 2

    render_hook(view, "delete", %{})
    assert length(tree(view)["root"]["children"]) == 1
    assert :sys.get_state(view.pid).socket.assigns.selected == root
  end

  test "style edits apply at the breakpoint being edited; bad values are refused", %{
    view: view,
    root: root
  } do
    render_click(view, "breakpoint", %{"bp" => "mobile"})

    view
    |> element("form[phx-change=style]")
    |> render_change(%{"_target" => ["style", "gap"], "style" => %{"gap" => "4px"}})

    assert Tree.find(tree(view), root)["styles"]["mobile"]["gap"] == "4px"

    html =
      view
      |> element("form[phx-change=style]")
      |> render_change(%{"_target" => ["style", "gap"], "style" => %{"gap" => "4px; color: red"}})

    assert html =~ "not allowed"
    assert Tree.find(tree(view), root)["styles"]["mobile"]["gap"] == "4px"

    render_click(view, "style_reset", %{"prop" => "gap"})
    refute Map.has_key?(Tree.find(tree(view), root)["styles"], "mobile")
  end

  test "grid controls appear only on a grid container", %{view: view, root: root} do
    refute render(view) =~ "grid-template-columns"
    render_click(view, "style_set", %{"prop" => "display", "value" => "grid"})
    assert render(view) =~ "grid-template-columns"
    assert Tree.find(tree(view), root)["styles"]["base"]["display"] == "grid"
  end

  test "a choice chip sets its own value, and clicking the set one clears it", %{view: view} do
    render_click(view, "add", %{"type" => "div"})
    [div] = tree(view)["root"]["children"]
    assert div["styles"]["base"]["flex-direction"] == "column"

    chip = ~s|button[phx-value-prop="flex-direction"][aria-pressed]:not([aria-pressed="true"])|
    view |> element(chip, "row-reverse") |> render_click()
    assert Tree.find(tree(view), div["id"])["styles"]["base"]["flex-direction"] == "row-reverse"

    view
    |> element(~s|button[phx-value-prop="flex-direction"][aria-pressed="true"]|)
    |> render_click()

    refute Map.has_key?(Tree.find(tree(view), div["id"])["styles"]["base"], "flex-direction")
  end

  test "copy and paste a node through the client", %{view: view} do
    render_click(view, "add", %{"type" => "heading"})
    [h] = tree(view)["root"]["children"]
    render_hook(view, "select", %{"id" => h["id"]})
    render_hook(view, "copy", %{})
    assert_push_event(view, "vb:clipboard", %{node: node})

    render_hook(view, "paste", %{"node" => node})
    [a, b] = tree(view)["root"]["children"]
    assert a["props"] == b["props"]
    refute a["id"] == b["id"]
  end

  test "publish, and a stale tab stops saving instead of overwriting", ctx do
    %{view: view, doc: doc} = ctx
    render_click(view, "add", %{"type" => "heading"})
    render_click(view, "publish", %{})
    stored = Documents.get_document(doc.uuid)
    assert stored.published == tree(view)

    # Another tab saves first.
    {:ok, _} = Documents.save_draft(doc.uuid, stored.draft, stored.draft_revision)
    render_click(view, "add", %{"type" => "paragraph"})
    Process.sleep(900)
    assert render(view) =~ "changed somewhere else"
    assert length(Documents.get_document(doc.uuid).draft["root"]["children"]) == 1

    render_click(view, "overwrite", %{})
    assert length(Documents.get_document(doc.uuid).draft["root"]["children"]) == 2
  end

  test "page tab: variables and meta", %{view: view, doc: doc} do
    render_click(view, "tab", %{"tab" => "page"})
    view |> form("#vb-var-new", var: %{name: "brand", value: "#ff0000"}) |> render_submit()
    assert tree(view)["vars"] == %{"brand" => "#ff0000"}

    html = view |> form("#vb-var-new", var: %{name: "x", value: "url(a)"}) |> render_submit()
    assert html =~ "url() is not allowed"

    # Typing only validates; saving is explicit.
    view |> form("#vb-meta", meta: %{title: "Renamed", slug: "renamed"}) |> render_change()
    refute Documents.get_document(doc.uuid).slug == "renamed"

    view |> form("#vb-meta", meta: %{title: "Renamed", slug: "renamed"}) |> render_submit()
    assert Documents.get_document(doc.uuid).slug == "renamed"
  end

  test "malformed events are ignored, and overwrite needs a conflict", %{view: view, root: root} do
    for {event, params} <- [
          {"text_edit", %{"id" => root, "text" => 1}},
          {"tab", %{"tab" => "layout"}},
          {"select", %{}},
          {"drop", %{"target" => root}},
          {"var_add", %{"var" => %{"name" => 1, "value" => "x"}}},
          {"var_change", %{"var" => []}},
          {"meta", %{"meta" => []}},
          {"nonsense", %{}},
          {"overwrite", %{}},
          {"duplicate", %{}}
        ] do
      render_hook(view, event, params)
    end

    assert Process.alive?(view.pid)
    assert tree(view)["root"]["children"] == []
    assert render(view) =~ "vb-editor"
  end

  test "an edit still waiting for autosave is saved when the editor closes", %{
    view: view,
    doc: doc
  } do
    render_click(view, "add", %{"type" => "heading"})
    Process.flag(:trap_exit, true)
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, {:shutdown, :closed})
    assert_receive {:DOWN, ^ref, _, _, _}
    assert [%{"type" => "heading"}] = Documents.get_document(doc.uuid).draft["root"]["children"]
  end

  test "an unknown document goes back to the list", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/admin/visual-builder"}}} =
             live(conn, "/admin/visual-builder/#{Ecto.UUID.generate()}/edit")
  end
end
