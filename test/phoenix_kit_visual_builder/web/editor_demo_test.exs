defmodule PhoenixKitVisualBuilder.Web.EditorDemoTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Schemas.Document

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
