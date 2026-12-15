defmodule PhoenixKitVisualBuilder.ReviewRegressionsTest do
  use PhoenixKitVisualBuilder.LiveCase

  alias PhoenixKitVisualBuilder.{Breakpoints, ContextMenu, Style, StyleSchema, Tree}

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
             "@media (width > 767px) and (width <= 1024px){.vb-doc .vb-n-#{ctx.div}{display:none!important}}"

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
    # Mobile showed its shorthand and its own top; Desktop now shows both.
    assert styles["base"]["padding"] == "56px 16px"
    assert styles["base"]["padding-top"] == "8px"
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

  # ── Round 4: re-review of the round-3 fixes ─────────────────────────

  defp put_styles(doc, id, styles) do
    Enum.reduce(styles, doc, fn {bp, decls}, doc ->
      Enum.reduce(decls, doc, fn {prop, value}, doc ->
        {:ok, doc} = Tree.put_style(doc, id, bp, prop, value)
        doc
      end)
    end)
  end

  defp styles(doc, id), do: Tree.find(doc, id)["styles"]

  test "R10 border sides: computed widths, variables, keywords, case", _ctx do
    side = &ContextMenu.side_value(%{"base" => &1}, "base", "border", "top")

    assert side.(%{"border" => "calc(1px + 1px) solid red"}) ==
             {"calc(1px + 1px) solid red", :own}

    assert side.(%{"border" => "1px SOLID red"}) == {"1px solid red", :own}
    assert side.(%{"border-width" => "4px"}) == {"none", :own}
    assert side.(%{"border" => "var(--vb-b)"}) == nil
    assert side.(%{"border" => "2px solid red", "border-style" => "initial"}) == nil
  end

  test "R11 a narrower shorthand hides a wider longhand", ctx do
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"padding-top" => "40px"},
        "tablet" => %{"padding" => "0"}
      })

    st = styles(doc, ctx.div)
    refute Map.has_key?(Style.effective(st, "tablet"), "padding-top")
    assert Style.source(st, "tablet", "padding-top") == :unset
    assert Style.source(st, "base", "padding-top") == {:own, "40px"}
    # Same breakpoint: the longhand still wins over its shorthand.
    doc = put_styles(doc, ctx.div, %{"tablet" => %{"padding-top" => "8px"}})
    assert Style.effective(styles(doc, ctx.div), "mobile")["padding-top"] == "8px"
  end

  test "R12 promote keeps what the screen shows, everywhere", ctx do
    # Tablet's shorthand would reset the promoted Mobile longhand.
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "tablet" => %{"padding" => "12px"},
        "mobile" => %{"padding-top" => "8px"}
      })

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "padding-top"})
    st = styles(doc, ctx.div)
    for bp <- Breakpoints.keys(), do: assert(Style.effective(st, bp)["padding-top"] == "8px")

    # Border parts on Desktop go with "border".
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{
          "border-width" => "1px",
          "border-style" => "solid",
          "border-color" => "#e5e7eb"
        },
        "mobile" => %{"border" => "2px dashed #000", "border-width" => "8px"}
      })

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "border"})

    st = styles(doc, ctx.div)

    assert Map.take(st["base"], ~w(border border-width border-style border-color)) ==
             %{"border" => "8px dashed #000"}

    assert Map.keys(st) == ["base"]

    # Mobile shows Desktop's padding and its own top: nothing to do.
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"padding" => "96px 24px", "padding-top" => "40px"}
      })

    assert {:ok, ^doc, _} =
             ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "padding"})

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "mobile"}, %{
        "surface" => "prop",
        "prop" => "padding"
      })

    assert Enum.find(menu["items"], &(&1["label"] == "Use on all screens"))["disabled"]
  end

  test "R13 reset on a breakpoint clears border parts too", ctx do
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "mobile" => %{"border" => "2px dashed", "border-width" => "4px"}
      })

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "mobile"}, %{
        "surface" => "prop",
        "prop" => "border"
      })

    reset =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Reset on"))
      )

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "mobile", reset["action"], reset["args"])
    refute Map.has_key?(styles(doc, ctx.div), "mobile")
  end

  test "R14 crossed brackets, root hidden, fractional widths, unwrap unknown", ctx do
    assert {:error, _} = Style.validate_value("calc([1px)]")
    assert {:error, _} = Style.validate_value("[a calc(1px])")
    assert {:ok, _} = Style.validate_value("calc((1px + 2px) * 2)")

    root =
      Tree.normalize(%{"root" => %{"type" => "root", "id" => "aaaa", "hidden" => ["base"]}})[
        "root"
      ]

    assert root["hidden"] == []

    assert Breakpoints.only_query("base") == "(width > 1024px)"
    assert Breakpoints.only_query("tablet") == "(width > 767px) and (width <= 1024px)"
    assert Breakpoints.only_query("mobile") == "(width <= 767px)"

    doc =
      Tree.normalize(%{
        "root" => %{
          "type" => "root",
          "children" => [
            %{"type" => "x.gone", "id" => "gone1", "children" => [%{"type" => "paragraph"}]}
          ]
        }
      })

    assert {:ok, doc, _} = Tree.unwrap(doc, "gone1")
    assert [%{"type" => "paragraph"}] = doc["root"]["children"]
    _ = ctx
  end

  # ── Round 5 ─────────────────────────────────────────────────────────

  test "R17 every allowed shorthand hides the wider longhands it resets", ctx do
    cases = [
      {"row-gap", "8px", "gap", "24px"},
      {"flex-direction", "column", "flex-flow", "row wrap"},
      {"top", "10px", "inset", "0"},
      {"background-color", "#fff", "background", "none"},
      {"font-size", "20px", "font", "12px serif"},
      {"align-items", "center", "place-items", "start"},
      {"grid-template-columns", "1fr", "grid", "auto / 1fr 1fr"},
      {"grid-column", "1", "grid-area", "2 / 2"},
      {"border-top", "2px solid red", "border-width", "8px"}
    ]

    for {long, lv, short, sv} <- cases do
      doc = put_styles(ctx.doc, ctx.div, %{"base" => %{long => lv}, "tablet" => %{short => sv}})
      st = styles(doc, ctx.div)
      refute Map.has_key?(Style.effective(st, "tablet"), long), "#{short} should hide #{long}"
      assert Style.source(st, "mobile", long) == :unset
    end
  end

  test "R18 promoting a border keeps exactly what the screen shows", ctx do
    side = fn doc, bp, s -> ContextMenu.side_value(styles(doc, ctx.div), bp, "border", s) end

    # Desktop border + top; Tablet colour: Tablet shows a blue top.
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border" => "1px solid black", "border-top" => "2px solid red"},
        "tablet" => %{"border-color" => "blue"}
      })

    before = for s <- ~w(top right bottom left), do: elem(side.(doc, "tablet", s), 0)
    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", "promote", %{"prop" => "border"})

    for bp <- Breakpoints.keys() do
      assert for(s <- ~w(top right bottom left), do: elem(side.(doc, bp, s), 0)) == before
    end

    # Mobile width over Tablet top: promoting the side keeps Mobile's look.
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border" => "1px solid blue"},
        "mobile" => %{"border-width" => "8px", "border-top" => "2px solid red"}
      })

    before = for s <- ~w(top right bottom left), do: elem(side.(doc, "mobile", s), 0)
    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "border-top"})
    assert for(s <- ~w(top right bottom left), do: elem(side.(doc, "mobile", s), 0)) == before

    # A variable: nothing to promote.
    doc = put_styles(ctx.doc, ctx.div, %{"mobile" => %{"border" => "var(--vb-b)"}})
    assert {:error, _} = ContextMenu.run(doc, ctx.div, "mobile", "promote", %{"prop" => "border"})
  end

  test "R19 promote a gap over a narrower shorthand, and a shorthand set only by its sides",
       ctx do
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"row-gap" => "8px"},
        "tablet" => %{"gap" => "24px"}
      })

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", "promote", %{"prop" => "gap"})
    st = styles(doc, ctx.div)
    for bp <- Breakpoints.keys(), do: assert(Style.effective(st, bp)["gap"] == "24px")
    for bp <- Breakpoints.keys(), do: refute(Map.has_key?(Style.effective(st, bp), "row-gap"))

    doc = put_styles(ctx.doc, ctx.div, %{"mobile" => %{"padding-top" => "8px"}})
    state = %{tree: doc, selected: ctx.div, breakpoint: "mobile"}
    menu = ContextMenu.build(state, %{"surface" => "prop", "prop" => "padding"})
    refute Enum.find(menu["items"], &(&1["label"] == "Use on all screens"))["disabled"]
  end

  test "R20 reset hint names the shorthand that stays; unwrap of a missing component is offered",
       ctx do
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"padding-top" => "40px"},
        "tablet" => %{"padding" => "12px", "padding-top" => "8px"}
      })

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "tablet"}, %{
        "surface" => "prop",
        "prop" => "padding-top"
      })

    reset =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Reset on"))
      )

    assert reset["hint"] == "from padding · Tablet"

    doc =
      Tree.normalize(%{
        "root" => %{
          "type" => "root",
          "children" => [
            %{"type" => "x.gone", "id" => "gone1", "children" => [%{"type" => "paragraph"}]}
          ]
        }
      })

    menu =
      ContextMenu.build(%{tree: doc, selected: "gone1", breakpoint: "base"}, %{
        "surface" => "node",
        "id" => "gone1"
      })

    arrange = Enum.find(menu["items"], &(&1["label"] == "Arrange"))

    unwrap =
      Enum.find(
        arrange["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Unwrap"))
      )

    refute unwrap["disabled"]
  end

  # ── Round 6 ─────────────────────────────────────────────────────────

  test "R21 border tokens: signed and exponent widths, dropped unitless widths", _ctx do
    side = &ContextMenu.side_value(&1, "tablet", "border", "top")
    assert side.(%{"tablet" => %{"border" => "+2px solid red"}}) == {"+2px solid red", :own}
    assert side.(%{"tablet" => %{"border" => "1e1px solid"}}) == {"1e1px solid", :own}

    # The browser drops `border-width: 8`; the 2px border stays.
    styles = %{"base" => %{"border" => "2px solid #000"}, "tablet" => %{"border-width" => "8"}}
    assert {"2px solid #000", _} = side.(styles)
  end

  test "R22 promote leaves sides nothing styled alone", ctx do
    doc = put_styles(ctx.doc, ctx.div, %{"tablet" => %{"border-top" => "2px solid red"}})
    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", "promote", %{"prop" => "border"})
    st = styles(doc, ctx.div)
    assert Map.take(st["base"], StyleSchema.border_family()) == %{"border-top" => "2px solid red"}
    refute Map.has_key?(st, "tablet")

    # On Desktop, with only a top border, it changes nothing.
    doc = put_styles(ctx.doc, ctx.div, %{"base" => %{"border-top" => "2px solid red"}})

    assert {:ok, ^doc, _} =
             ContextMenu.run(doc, ctx.div, "base", "promote", %{"prop" => "border"})
  end

  test "R23 reset hints say what is left", ctx do
    hint = fn doc, bp, prop ->
      menu =
        ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: bp}, %{
          "surface" => "prop",
          "prop" => prop
        })

      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Reset on"))
      )["hint"]
    end

    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border" => "1px solid black"},
        "tablet" => %{"border-width" => "8px"}
      })

    assert hint.(doc, "tablet", "border-width") == "from border · Desktop"

    doc =
      put_styles(ctx.doc, ctx.div, %{
        "tablet" => %{"border-color" => "blue", "border-top" => "1px solid red"}
      })

    assert hint.(doc, "tablet", "border-top") == "none"

    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border-top" => "2px solid red"},
        "tablet" => %{"border-width" => "8px"},
        "mobile" => %{"border-top" => "1px dashed green"}
      })

    assert hint.(doc, "mobile", "border-top") == "8px solid red · Tablet"
  end

  # ── Round 7 ─────────────────────────────────────────────────────────

  test "R24 zero widths, dropped declarations do not count, variables in hints", ctx do
    side = &ContextMenu.side_value(&1, "tablet", "border", "top")

    for zero <- ~w(0 0.0 +0 -0 .0 0e0 0.0e2) do
      assert side.(%{"tablet" => %{"border" => "#{zero} solid red"}}) ==
               {"#{zero} solid red", :own}
    end

    # `border-width: 8` is dropped: Desktop's border shows, from Desktop.
    styles = %{"base" => %{"border" => "2px solid #000"}, "tablet" => %{"border-width" => "8"}}
    assert side.(styles) == {"2px solid #000", {:inherited, "base"}}

    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border-top" => "2px solid red"},
        "tablet" => %{"border-width" => "8"}
      })

    {:ok, doc, _} = ContextMenu.run(doc, ctx.div, "tablet", "promote", %{"prop" => "border"})

    assert Map.take(styles(doc, ctx.div)["base"], StyleSchema.border_family()) == %{
             "border-top" => "2px solid red"
           }

    # A variable with a dropped-looking token is the browser's call.
    assert side.(%{
             "base" => %{"border" => "2px solid #000"},
             "tablet" => %{"border" => "var(--x) 8"}
           }) == nil

    doc =
      put_styles(ctx.doc, ctx.div, %{
        "tablet" => %{"border" => "var(--b)", "border-top" => "1px solid red"}
      })

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "tablet"}, %{
        "surface" => "prop",
        "prop" => "border-top"
      })

    reset =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Reset on"))
      )

    assert reset["hint"] == "from border · Tablet"
  end

  test "R25 hints over variables skip dropped declarations", ctx do
    doc =
      put_styles(ctx.doc, ctx.div, %{
        "base" => %{"border" => "var(--b)"},
        "tablet" => %{"border-width" => "8", "border-top" => "1px solid red"}
      })

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "tablet"}, %{
        "surface" => "prop",
        "prop" => "border-top"
      })

    reset =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Reset on"))
      )

    assert reset["hint"] == "from border · Desktop"

    menu =
      ContextMenu.build(%{tree: doc, selected: ctx.div, breakpoint: "tablet"}, %{
        "surface" => "node",
        "id" => ctx.div,
        "zone" => "top"
      })

    border =
      Enum.find(
        menu["items"],
        &(is_binary(&1["label"]) and String.starts_with?(&1["label"], "Border"))
      )

    assert Enum.find(border["items"], &(&1["label"] == "Reset this side"))["hint"] ==
             "back to a variable"
  end

  describe "editor (demo)" do
    defp state(view), do: :sys.get_state(view.pid).socket.assigns

    test "R15 unknown inspector groups are ignored", %{conn: conn} do
      {:ok, view, _} = live(conn, "/demo")
      before = state(view).open_groups
      for i <- 1..50, do: render_hook(view, "toggle_group", %{"group" => "g#{i}"})
      assert state(view).open_groups == before
      render_hook(view, "toggle_group", %{"group" => "typography"})
      refute MapSet.member?(state(view).open_groups, "typography")
    end

    test "R16 undo puts the selection back where it was", %{conn: conn} do
      {:ok, view, _} = live(conn, "/demo")
      tree = state(view).tree
      [first | _] = tree["root"]["children"]
      render_hook(view, "select", %{"id" => first["id"]})

      render_hook(view, "menu_run", %{
        "id" => first["id"],
        "bp" => "base",
        "action" => "wrap",
        "args" => %{"type" => "div"}
      })

      refute state(view).selected == first["id"]
      render_hook(view, "undo", %{})
      assert state(view).selected == first["id"]
    end

    test "R26 the hover preview keeps this screen size's longhands after a shorthand", %{
      conn: conn
    } do
      {:ok, view, _} = live(conn, "/demo")
      [first | _] = state(view).tree["root"]["children"]
      render_hook(view, "select", %{"id" => first["id"]})
      render_hook(view, "tab", %{"tab" => "style"})
      render_hook(view, "style_set", %{"prop" => "padding", "value" => "16px"})
      html = render_hook(view, "style_set", %{"prop" => "padding-top", "value" => "8px"})

      [_, keep] = Regex.run(~r/data-vb-keep="([^"]*)"/, html)
      keep = keep |> String.replace("&quot;", "\"") |> Jason.decode!()
      assert ["padding-top", "8px"] in keep["padding"]
      refute Map.has_key?(keep, "padding-top")
    end

    test "R27 kept declarations follow the saved order, narrower only", %{conn: conn} do
      {:ok, view, _} = live(conn, "/demo")
      [first | _] = state(view).tree["root"]["children"]
      render_hook(view, "select", %{"id" => first["id"]})
      render_hook(view, "tab", %{"tab" => "style"})
      render_hook(view, "style_set", %{"prop" => "border", "value" => "2px solid"})
      render_hook(view, "style_set", %{"prop" => "border-top", "value" => "4px solid red"})
      html = render_hook(view, "style_set", %{"prop" => "border-width", "value" => "1px"})

      [_, keep] = Regex.run(~r/data-vb-keep="([^"]*)"/, html)
      keep = keep |> String.replace("&quot;", "\"") |> Jason.decode!()

      assert Enum.map(keep["border"], &hd/1) == ["border-width", "border-top"]
      assert Enum.map(keep["border-width"], &hd/1) == ["border-top"]
      # A wider shorthand is never appended after a narrower property.
      refute Map.has_key?(keep, "border-top")
    end
  end
end
