defmodule PhoenixKitVisualBuilder.Web.PageControllerTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.Documents

  setup do
    PhoenixKitVisualBuilder.enable_system()
    {:ok, doc} = Documents.create_document(%{"title" => "Landing", "description" => "About <us>"})
    {:ok, doc: doc}
  end

  test "an unpublished page is not served", %{conn: conn, doc: doc} do
    assert_error_sent(404, fn -> get(conn, "/pages/#{doc.slug}") end)
  end

  test "a published page is a standalone document", %{conn: conn, doc: doc} do
    {:ok, _} = Documents.publish(doc.uuid, 1)
    html = conn |> get("/pages/#{doc.slug}") |> html_response(200)

    assert html =~ "<!DOCTYPE html>"
    assert html =~ "<title>Landing</title>"
    assert html =~ ~s(<meta name="description" content="About &lt;us&gt;">)
    assert html =~ "Build pages visually"
    assert html =~ "<style>"
    refute html =~ "data-vb-id"
    refute html =~ "noindex"
  end

  test "nothing is served while the module is off", %{conn: conn, doc: doc} do
    {:ok, _} = Documents.publish(doc.uuid, 1)
    PhoenixKitVisualBuilder.disable_system()
    assert_error_sent(404, fn -> get(conn, "/pages/#{doc.slug}") end)
  end

  test "only documents of kind page are served", %{conn: conn} do
    {:ok, mail} = Documents.create_document(%{"title" => "Mail", "kind" => "email"})
    {:ok, _} = Documents.publish(mail.uuid, 1)
    assert_error_sent(404, fn -> get(conn, "/pages/#{mail.slug}") end)

    :ok = Documents.set_front_page(mail.uuid)
    assert Documents.front_page() == nil
  end

  test "the draft preview is off while the module is off", %{conn: conn, doc: doc} do
    PhoenixKitVisualBuilder.disable_system()
    allowed = put_test_scope(conn, fake_scope())
    assert_error_sent(404, fn -> get(allowed, "/admin/visual-builder/#{doc.uuid}/preview") end)
  end

  test "the draft preview needs the module's permission", %{conn: conn, doc: doc} do
    assert_error_sent(404, fn -> get(conn, "/admin/visual-builder/#{doc.uuid}/preview") end)

    denied = put_test_scope(conn, fake_scope(permissions: []))
    assert_error_sent(404, fn -> get(denied, "/admin/visual-builder/#{doc.uuid}/preview") end)

    allowed = put_test_scope(conn, fake_scope())
    html = allowed |> get("/admin/visual-builder/#{doc.uuid}/preview") |> html_response(200)
    assert html =~ "Draft preview"
    assert html =~ ~s(<meta name="robots" content="noindex, nofollow">)
  end

  describe "front page plug" do
    test "falls through to the host's own / until a published front page is set", %{
      conn: conn,
      doc: doc
    } do
      assert conn |> get("/") |> response(200) == "host home"

      :ok = Documents.set_front_page(doc.uuid)
      assert conn |> get("/") |> response(200) == "host home"

      {:ok, _} = Documents.publish(doc.uuid, 1)
      assert conn |> get("/") |> html_response(200) =~ "<title>Landing</title>"

      PhoenixKitVisualBuilder.disable_system()
      assert conn |> get("/") |> response(200) == "host home"
    end

    test "leaves other paths and methods alone", %{conn: conn, doc: doc} do
      :ok = Documents.set_front_page(doc.uuid)
      {:ok, _} = Documents.publish(doc.uuid, 1)
      assert conn |> get("/?x=1") |> html_response(200) =~ "Landing"
      assert_error_sent(404, fn -> get(conn, "/pages/nope") end)
    end
  end
end
