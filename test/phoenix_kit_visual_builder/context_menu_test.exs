defmodule PhoenixKitVisualBuilder.ContextMenuTest do
  use ExUnit.Case, async: true

  alias PhoenixKitVisualBuilder.ContextMenu
  alias PhoenixKitVisualBuilder.Tree

  setup do
    doc = Tree.new_document()
    root = doc["root"]["id"]
    {:ok, doc, div} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, h} = Tree.insert(doc, "heading", div, :inside)
    {:ok, doc, p} = Tree.insert(doc, "paragraph", div, :inside)
    {:ok, doc: doc, root: root, div: div, h: h, p: p}
  end

  defp state(doc, selected, bp \\ "base"),
    do: %{tree: doc, selected: selected, breakpoint: bp, has_clipboard: false}

  defp labels(items),
    do: items |> Enum.map(&(&1["label"] || &1["heading"])) |> Enum.reject(&is_nil/1)

  defp find(items, label), do: Enum.find(items, &(&1["label"] == label))

  defp find_prefix(items, prefix),
    do: Enum.find(items, &(is_binary(&1["label"]) and String.starts_with?(&1["label"], prefix)))

  test "a div's body menu has its own items, then every element's", ctx do
    menu =
      ContextMenu.build(state(ctx.doc, ctx.div), %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "body"
      })

    names = labels(menu["items"])
    assert menu["title"] == "Div"
    assert menu["context"] == nil
    assert menu["breakpoint"] =~ "Desktop"

    for expected <- ~w(Layout Background Insert Duplicate Cut Copy Paste Styles Arrange Delete),
        do: assert(expected in names, "missing #{expected} in #{inspect(names)}")

    # The tag select becomes a submenu with the current value checked.
    tag = find(menu["items"], "HTML tag")
    assert Enum.find(tag["items"], & &1["checked"])["args"] == %{"key" => "tag", "value" => "div"}

    # Nothing to paste yet.
    assert find(menu["items"], "Paste")["disabled"]
    # The flex div has a gap submenu.
    assert find(menu["items"], "Gap")
  end

  test "a heading offers edit text, level and turning into a paragraph", ctx do
    menu = ContextMenu.build(state(ctx.doc, ctx.h), %{"surface" => "node", "id" => ctx.h})
    assert find(menu["items"], "Edit text")
    level = find(menu["items"], "Level")
    assert level["hint"] == "H2"
    turn = find(menu["items"], "Turn into")
    assert Enum.map(turn["items"], & &1["args"]) == [%{"type" => "paragraph"}]
    refute find(menu["items"], "Background")
  end

  test "an edge offers that side's padding, margin and border", ctx do
    {:ok, doc} = Tree.put_style(ctx.doc, ctx.div, "base", "padding", "8px 20px")

    menu =
      ContextMenu.build(state(doc, ctx.div, "tablet"), %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "right"
      })

    assert menu["context"] == "Right edge"
    assert menu["breakpoint"] =~ "Tablet"
    padding = find_prefix(menu["items"], "Padding")
    # Read out of Desktop's shorthand.
    assert padding["hint"] == "20px · Desktop"
    assert padding["preview"] == %{"area" => "padding", "sides" => ["right"]}
    preset = find(padding["items"], "48px")
    assert preset["args"] == %{"set" => %{"padding-right" => "48px"}}
    all = find(padding["items"], "Use on all sides")

    assert all["args"]["set"] == %{
             "padding" => "20px",
             "padding-top" => "",
             "padding-right" => "",
             "padding-bottom" => "",
             "padding-left" => ""
           }

    # Nothing of its own on Tablet to reset.
    assert find(padding["items"], "Reset this side")["disabled"]
    assert find_prefix(menu["items"], "Margin")
    assert find(menu["items"], "Border")
    # The element's own actions follow.
    assert find(menu["items"], "Delete")
  end

  test "a corner offers that corner's radius", ctx do
    menu =
      ContextMenu.build(state(ctx.doc, ctx.div), %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "bottom-left"
      })

    radius = find(menu["items"], "Corner radius")

    assert find(radius["items"], "8px")["args"] == %{
             "set" => %{"border-bottom-left-radius" => "8px"}
           }

    assert find_prefix(menu["items"], "Padding · inside · Bottom + Left")
  end

  test "the page gets its own menu", ctx do
    menu =
      ContextMenu.build(state(ctx.doc, ctx.root), %{
        "surface" => "node",
        "id" => ctx.root,
        "zone" => "top"
      })

    names = labels(menu["items"])
    assert menu["title"] == "Page"
    assert "Add section" in names
    refute "Delete" in names
    refute "Duplicate" in names
  end

  test "palette and property menus", ctx do
    menu =
      ContextMenu.build(state(ctx.doc, ctx.h), %{"surface" => "palette", "type" => "paragraph"})

    assert Enum.map(menu["items"], & &1["args"]["position"]) == ["before", "after"]

    {:ok, doc} = Tree.put_style(ctx.doc, ctx.h, "tablet", "color", "red")

    menu =
      ContextMenu.build(state(doc, ctx.h, "tablet"), %{"surface" => "prop", "prop" => "color"})

    reset = find(menu["items"], "Reset on Tablet")
    refute reset["disabled"]
    assert reset["hint"] == "unset"
    refute find(menu["items"], "Use on all screens")["disabled"]

    assert ContextMenu.build(state(doc, ctx.h), %{"surface" => "prop", "prop" => "behavior"}) ==
             nil

    assert ContextMenu.build(state(doc, ctx.h), %{"surface" => "nope"}) == nil
    assert ContextMenu.build(state(doc, ctx.h), %{"surface" => "node", "id" => "missing"}) == nil
  end

  test "side values come from the nearest breakpoint, longhand first" do
    styles = %{
      "base" => %{"margin" => "1px 2px 3px", "border-radius" => "4px 8px"},
      "tablet" => %{"margin-left" => "9px"}
    }

    assert ContextMenu.side_value(styles, "base", "margin", "top") == {"1px", :own}
    assert ContextMenu.side_value(styles, "base", "margin", "left") == {"2px", :own}
    assert ContextMenu.side_value(styles, "base", "margin", "bottom") == {"3px", :own}

    assert ContextMenu.side_value(styles, "mobile", "margin", "left") ==
             {"9px", {:inherited, "tablet"}}

    assert ContextMenu.side_value(styles, "mobile", "margin", "top") ==
             {"1px", {:inherited, "base"}}

    assert ContextMenu.side_value(styles, "base", "border-radius", "bottom-right") ==
             {"4px", :own}

    assert ContextMenu.side_value(styles, "base", "border-radius", "top-right") == {"8px", :own}
    assert ContextMenu.side_value(styles, "base", "padding", "top") == nil

    calc = %{"base" => %{"padding" => "calc(1px + 2px) 4px"}}
    assert ContextMenu.side_value(calc, "base", "padding", "top") == {"calc(1px + 2px)", :own}
  end

  describe "run/5" do
    test "style sets several properties as one change, or none", ctx do
      {:ok, doc, id} =
        ContextMenu.run(ctx.doc, ctx.div, "tablet", "style", %{
          "set" => %{"padding" => "8px", "padding-top" => ""}
        })

      assert id == ctx.div
      assert Tree.find(doc, ctx.div)["styles"]["tablet"] == %{"padding" => "8px"}

      assert {:error, _} =
               ContextMenu.run(ctx.doc, ctx.div, "base", "style", %{
                 "set" => %{"padding" => "8px", "behavior" => "x"}
               })
    end

    test "promote makes the value Desktop's and drops the overrides", ctx do
      {:ok, doc} = Tree.put_style(ctx.doc, ctx.h, "tablet", "color", "red")
      {:ok, doc} = Tree.put_style(doc, ctx.h, "mobile", "color", "blue")
      {:ok, doc, _} = ContextMenu.run(doc, ctx.h, "tablet", "promote", %{"prop" => "color"})
      styles = Tree.find(doc, ctx.h)["styles"]
      assert styles["base"]["color"] == "red"
      refute get_in(styles, ["tablet", "color"])
      refute get_in(styles, ["mobile", "color"])
    end

    test "structure actions", ctx do
      {:ok, doc, wrapper} = ContextMenu.run(ctx.doc, ctx.p, "base", "wrap", %{})
      assert Tree.parent(doc, ctx.p)["id"] == wrapper
      {:ok, doc, first} = ContextMenu.run(doc, wrapper, "base", "unwrap", %{})
      assert first == ctx.p
      {:ok, doc, _} = ContextMenu.run(doc, ctx.p, "base", "move", %{"dir" => "up"})
      assert Enum.map(Tree.find(doc, ctx.div)["children"], & &1["id"]) == [ctx.p, ctx.h]
      {:ok, doc, _} = ContextMenu.run(doc, ctx.h, "base", "convert", %{"type" => "paragraph"})
      assert Tree.find(doc, ctx.h)["type"] == "paragraph"
      {:ok, doc, section} = ContextMenu.run(doc, ctx.root, "base", "add_section", %{})
      assert Tree.find(doc, section)["props"]["tag"] == "section"
      {:ok, doc, parent} = ContextMenu.run(doc, ctx.p, "base", "delete", %{})
      assert parent == ctx.div
      assert Tree.find(doc, ctx.p) == nil
    end

    test "refusals", ctx do
      assert {:error, _} = ContextMenu.run(ctx.doc, "missing", "base", "delete", %{})
      assert {:error, _} = ContextMenu.run(ctx.doc, ctx.div, "wide", "delete", %{})
      assert {:error, _} = ContextMenu.run(ctx.doc, ctx.div, "base", "explode", %{})
      assert {:error, _} = ContextMenu.run(ctx.doc, ctx.root, "base", "duplicate", %{})

      assert {:error, _} =
               ContextMenu.run(ctx.doc, ctx.div, "base", "insert", %{
                 "type" => "div",
                 "position" => "over"
               })

      assert :editor = ContextMenu.run(ctx.doc, ctx.div, "base", "copy", %{})
    end
  end
end
