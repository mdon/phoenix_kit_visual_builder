defmodule PhoenixKitVisualBuilder.Web.EditorDemoTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Schemas.Document
  alias PhoenixKitVisualBuilder.Tree

  defp tree(view), do: :sys.get_state(view.pid).socket.assigns.tree

  test "anyone can edit the example page, and nothing is stored", %{conn: conn} do
    {:ok, view, html} = live(conn, "/demo")
    assert html =~ "nothing is saved"
    refute html =~ "vb-publish"
    refute html =~ "vb-meta"

    starter = tree(view)
    render_click(view, "add", %{"type" => "heading"})
    assert length(tree(view)["root"]["children"]) == length(starter["root"]["children"]) + 1

    for event <- ~w(save publish reload overwrite) do
      render_click(view, event, %{})
    end

    render_hook(view, "meta", %{"meta" => %{"title" => "x", "slug" => "x"}})
    Process.sleep(900)

    assert Documents.list_documents() == []
    assert repo().aggregate(Document, :count) == 0
    assert Process.alive?(view.pid)
  end

  test "on a narrow screen one panel shows; adding an element returns to the canvas",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/demo")
    assert :sys.get_state(view.pid).socket.assigns.panel == "canvas"

    view |> element(~s|#vb-panels button[phx-value-panel="elements"]|) |> render_click()
    assert :sys.get_state(view.pid).socket.assigns.panel == "elements"

    render_click(view, "add", %{"type" => "paragraph"})
    assert :sys.get_state(view.pid).socket.assigns.panel == "canvas"

    render_click(view, "panel", %{"panel" => "nonsense"})
    assert :sys.get_state(view.pid).socket.assigns.panel == "canvas"
  end

  test "right-click menus: open selects and replies; a choice names its element and screen size",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/demo")
    root = tree(view)["root"]
    [section | _] = root["children"]

    render_hook(view, "menu_open", %{
      "target" => %{"surface" => "node", "id" => section["id"], "zone" => "top"}
    })

    assert_reply(view, %{menu: %{"title" => "Div · section"}, id: id, bp: "base"})
    assert id == section["id"]
    assert :sys.get_state(view.pid).socket.assigns.selected == section["id"]

    render_hook(view, "menu_run", %{
      "id" => section["id"],
      "bp" => "base",
      "action" => "style",
      "args" => %{"set" => %{"padding-top" => "64px"}}
    })

    assert Tree.find(tree(view), section["id"])["styles"]["base"]["padding-top"] == "64px"

    # Opened on Desktop, chosen after a switch to Mobile: refused.
    render_click(view, "breakpoint", %{"bp" => "mobile"})

    html =
      render_hook(view, "menu_run", %{
        "id" => section["id"],
        "bp" => "base",
        "action" => "style",
        "args" => %{"set" => %{"padding-top" => "0"}}
      })

    assert html =~ "screen size changed"
    assert Tree.find(tree(view), section["id"])["styles"]["base"]["padding-top"] == "64px"

    # Cut copies and deletes, in one undoable step.
    render_hook(view, "menu_run", %{"id" => section["id"], "bp" => "mobile", "action" => "cut"})
    assert_push_event(view, "vb:clipboard", %{node: %{"id" => _}})
    assert Tree.find(tree(view), section["id"]) == nil
    render_click(view, "undo", %{})
    assert Tree.find(tree(view), section["id"])

    # Unknown targets and junk give no menu and no crash.
    render_hook(view, "menu_open", %{"target" => %{"surface" => "node", "id" => "nope"}})
    assert_reply(view, %{menu: nil})
    render_hook(view, "menu_open", %{"junk" => 1})
    render_hook(view, "menu_run", %{"id" => 5})
    assert Process.alive?(view.pid)
  end

  test "reset brings back the example page", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/demo")
    starter = tree(view)
    render_click(view, "add", %{"type" => "paragraph"})
    render_click(view, "demo_reset", %{})
    assert length(tree(view)["root"]["children"]) == length(starter["root"]["children"])
  end

  test "errors show in the demo's own toast", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/demo")
    render_click(view, "add", %{"type" => "paragraph"})
    [_, _, p] = tree(view)["root"]["children"]

    html =
      render_hook(view, "drop", %{
        "source" => "new",
        "type" => "div",
        "target" => p["id"],
        "position" => "inside"
      })

    assert html =~ "Paragraph cannot contain Div"
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
