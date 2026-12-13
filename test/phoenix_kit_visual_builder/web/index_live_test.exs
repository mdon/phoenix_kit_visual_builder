defmodule PhoenixKitVisualBuilder.Web.IndexLiveTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.Documents

  setup %{conn: conn} do
    {:ok, conn: put_test_scope(conn, fake_scope())}
  end

  test "empty state, then create a page and land in the editor", %{conn: conn} do
    {:ok, view, html} = live(conn, "/admin/visual-builder")
    assert html =~ "No pages yet"

    view |> element("#vb-new-toggle") |> render_click()

    assert view |> form("#vb-new-form", document: %{title: "My Home"}) |> render_change() =~
             ~s(value="my-home")

    {:error, {:live_redirect, %{to: to}}} =
      view
      |> form("#vb-new-form", document: %{title: "My Home", slug: "my-home", template: "starter"})
      |> render_submit()

    [doc] = Documents.list_documents()
    assert to == "/admin/visual-builder/#{doc.uuid}/edit"
  end

  test "front page and delete", %{conn: conn} do
    {:ok, doc} = Documents.create_document(%{"title" => "Home"})
    {:ok, _view, html} = live(conn, "/admin/visual-builder")
    assert html =~ "Draft, not published"
    refute html =~ "Make front page"

    {:ok, _} = Documents.publish(doc.uuid, 1)
    {:ok, view, _} = live(conn, "/admin/visual-builder")
    view |> element("button[phx-click=set_front]") |> render_click()
    assert Documents.front_page_uuid() == doc.uuid
    assert render(view) =~ "Front page"

    view |> element("#vb-clear-front") |> render_click()
    assert Documents.front_page_uuid() == nil

    view |> element("button[phx-click=delete]") |> render_click()
    assert Documents.list_documents() == []
  end
end
