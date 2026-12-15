defmodule PhoenixKitVisualBuilder.ReviewRegressionsTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.{ContextMenu, Tree}

  setup do
    doc = Tree.new_document()
    root = doc["root"]["id"]
    {:ok, doc, div} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, h} = Tree.insert(doc, "heading", div, :inside)
    {:ok, doc: doc, root: root, div: div, h: h}
  end

  test "R1 unwrap of a leaf must not delete it", ctx do
    assert {:error, _} = Tree.unwrap(ctx.doc, ctx.h)
  end

  test "R2 convert must not drop text", ctx do
    assert {:error, _} = Tree.convert(ctx.doc, ctx.h, "div")
  end

  test "R3 paste refuses a nested root or unknown types", ctx do
    node = %{
      "type" => "div",
      "children" => [
        %{"type" => "x.gone", "props" => %{"a" => 1}, "children" => [%{"type" => "root"}]}
      ]
    }

    case Tree.insert_node(ctx.doc, node, ctx.root, :inside) do
      {:error, _} ->
        :ok

      {:ok, doc, _} ->
        refute Enum.any?(Tree.flatten(doc), fn {n, d} -> d > 0 and n["type"] == "root" end)
    end
  end

  test "R4 variables are capped", ctx do
    result =
      Enum.reduce_while(1..300, ctx.doc, fn i, doc ->
        case Tree.put_var(doc, "v#{i}", "1px") do
          {:ok, doc} -> {:cont, doc}
          {:error, _} -> {:halt, :capped}
        end
      end)

    assert result == :capped
  end

  test "R5 var_change with a map does not crash", %{conn: conn} do
    {:ok, view, _} = live(conn, "/demo")
    render_click(view, "tab", %{"tab" => "page"})
    render_hook(view, "var_change", %{"var" => %{"name" => %{"x" => 1}, "value" => "ok"}})
    assert Process.alive?(view.pid)
  end

  test "R6 border hint and all-sides see border-width", ctx do
    {:ok, doc} = Tree.put_style(ctx.doc, ctx.div, "base", "border", "1px solid")
    {:ok, doc} = Tree.put_style(doc, ctx.div, "base", "border-width", "4px")

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "base"}, %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "top"
      })

    border = Enum.find(menu["items"], &(&1["label"] == "Border"))
    assert border["hint"] =~ "4px"
  end

  test "R7 hide then show keeps the layout, and hides one screen size only", ctx do
    {:ok, doc} = Tree.put_style(ctx.doc, ctx.div, "base", "display", "grid")
    state = %{tree: doc, selected: ctx.div, breakpoint: "tablet"}
    menu = ContextMenu.build(state, %{"surface" => "node", "id" => ctx.div})
    vis = Enum.find(menu["items"], &(&1["label"] == "Visibility"))
    tablet = Enum.find(vis["items"], &(&1["label"] == "Show on Tablet"))
    assert tablet["checked"]

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", tablet["action"], tablet["args"])
    assert Tree.find(doc, ctx.div)["hidden"] == ["tablet"]

    css = PhoenixKitVisualBuilder.Renderer.render(doc)[:css]

    assert css =~
             "@media (min-width:768px) and (max-width:1024px){.vb-doc .vb-n-#{ctx.div}{display:none!important}}"

    editor_css = PhoenixKitVisualBuilder.Renderer.render(doc, target: :editor)[:css]
    refute editor_css =~ "display:none!important"

    menu = ContextMenu.build(%{state | tree: doc}, %{"surface" => "node", "id" => ctx.div})
    vis = Enum.find(menu["items"], &(&1["label"] == "Visibility"))
    assert vis["hint"] =~ "Tablet"
    tablet = Enum.find(vis["items"], &(&1["label"] == "Show on Tablet"))
    refute tablet["checked"]
    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", tablet["action"], tablet["args"])
    node = Tree.find(doc, ctx.div)
    assert node["hidden"] == []
    assert node["styles"]["base"]["display"] == "grid"
  end

  test "R8 radius halves, calc slashes, reset hints, brackets, promote with sides", ctx do
    styles = %{
      "base" => %{"border-radius" => "8px 16px / 4px", "padding" => "calc(16px / 2) 24px"}
    }

    assert ContextMenu.side_value(styles, "base", "border-radius", "top-right") ==
             {"16px 4px", :own}

    assert ContextMenu.side_value(styles, "base", "padding", "top") == {"calc(16px / 2)", :own}

    assert {:error, _} = PhoenixKitVisualBuilder.Style.validate_value("[a")
    assert {:ok, _} = PhoenixKitVisualBuilder.Style.validate_value("[full-start] 1fr [full-end]")
    assert {:ok, _} = PhoenixKitVisualBuilder.Style.validate_value("\"[\"")

    # Mobile hero: own shorthand 56px, own top 8px: reset goes back to 56px.
    {:ok, doc} = Tree.put_style(ctx.doc, ctx.div, "base", "padding", "96px 24px")
    {:ok, doc} = Tree.put_style(doc, ctx.div, "mobile", "padding", "56px 16px")
    {:ok, doc} = Tree.put_style(doc, ctx.div, "mobile", "padding-top", "8px")

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "mobile"}, %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "top"
      })

    padding =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Padding"))
      )

    assert Enum.find(padding["items"], &(&1["label"] == "Reset this side"))["hint"] ==
             "back to 56px"

    # Use on all screens for padding clears the sides too.
    {:ok, doc} = Tree.put_style(doc, ctx.div, "base", "padding-top", "40px")
    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "padding"})
    styles = Tree.find(doc, ctx.div)["styles"]
    assert styles["base"]["padding"] == "56px 16px"
    refute styles["base"]["padding-top"]
    refute Map.has_key?(styles, "mobile")
  end

  test "R9 a normalised non-root top keeps its depth budget" do
    deep =
      Enum.reduce(1..41, %{"type" => "div", "children" => []}, fn _, acc ->
        %{"type" => "div", "children" => [acc]}
      end)

    once = Tree.normalize(%{"root" => deep})
    assert Tree.normalize(once) == once
  end
end
