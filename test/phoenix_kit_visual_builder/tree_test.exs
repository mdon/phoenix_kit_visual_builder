defmodule PhoenixKitVisualBuilder.TreeTest do
  use ExUnit.Case, async: true

  alias PhoenixKitVisualBuilder.Templates
  alias PhoenixKitVisualBuilder.Tree

  setup do
    doc = Tree.new_document()
    {:ok, doc: doc, root: doc["root"]["id"]}
  end

  test "insert inside, before and after", %{doc: doc, root: root} do
    {:ok, doc, div} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, p} = Tree.insert(doc, "paragraph", div, :inside)
    {:ok, doc, h} = Tree.insert(doc, "heading", p, :before)
    {:ok, doc, p2} = Tree.insert(doc, "paragraph", p, :after)

    assert Enum.map(Tree.find(doc, div)["children"], & &1["id"]) == [h, p, p2]
    assert Tree.path(doc, p2) == [root, div, p2]
    assert Tree.parent(doc, p2)["id"] == div
  end

  test "the child policy is enforced", %{doc: doc, root: root} do
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)
    assert {:error, "Paragraph cannot contain Div"} = Tree.insert(doc, "div", p, :inside)
    assert {:error, "unknown component"} = Tree.insert(doc, "nope", root, :inside)
    assert {:error, _} = Tree.insert(doc, "root", root, :inside)
    assert {:error, _} = Tree.insert(doc, "div", root, :before)
    assert {:error, "no such node"} = Tree.insert(doc, "div", "zzzzzzzz", :inside)
  end

  test "move, and a node cannot move into itself", %{doc: doc, root: root} do
    {:ok, doc, a} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, b} = Tree.insert(doc, "div", a, :inside)
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)

    {:ok, moved} = Tree.move(doc, p, b, :inside)
    assert Tree.path(moved, p) == [root, a, b, p]

    assert {:error, "a node cannot move into itself"} = Tree.move(doc, a, b, :inside)
    assert {:error, "a node cannot move into itself"} = Tree.move(doc, a, a, :after)
    assert {:error, _} = Tree.move(doc, root, a, :inside)
  end

  test "delete takes the subtree; the root stays", %{doc: doc, root: root} do
    {:ok, doc, a} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, p} = Tree.insert(doc, "paragraph", a, :inside)
    {:ok, doc} = Tree.delete(doc, a)
    assert Tree.find(doc, p) == nil
    assert {:error, _} = Tree.delete(doc, root)
  end

  test "duplicate copies with fresh ids, right after the original", %{doc: doc, root: root} do
    {:ok, doc, a} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, _p} = Tree.insert(doc, "paragraph", a, :inside)
    {:ok, doc, copy} = Tree.duplicate(doc, a)

    assert Enum.map(doc["root"]["children"], & &1["id"]) == [a, copy]
    ids = doc |> Tree.flatten() |> Enum.map(fn {n, _} -> n["id"] end)
    assert length(ids) == length(Enum.uniq(ids))
  end

  test "props are cast by the component", %{doc: doc, root: root} do
    {:ok, doc, h} = Tree.insert(doc, "heading", root, :inside)
    {:ok, doc} = Tree.put_props(doc, h, %{"level" => "h9", "text" => "Hi\r\nthere", "evil" => 1})
    assert Tree.find(doc, h)["props"] == %{"level" => "h2", "text" => "Hi\nthere"}
  end

  test "styles go through the checker", %{doc: doc, root: root} do
    assert {:ok, doc} = Tree.put_style(doc, root, "mobile", "gap", "4px")
    assert Tree.find(doc, root)["styles"]["mobile"] == %{"gap" => "4px"}
    assert {:error, _} = Tree.put_style(doc, root, "base", "color", "red;}")
  end

  test "variables", %{doc: doc} do
    {:ok, doc} = Tree.put_var(doc, "brand", "#123456")
    assert doc["vars"] == %{"brand" => "#123456"}
    assert {:error, _} = Tree.put_var(doc, "Bad Name", "1")
    assert {:error, _} = Tree.put_var(doc, "x", "url(a)")
    {:ok, doc} = Tree.put_var(doc, "brand", "")
    assert doc["vars"] == %{}
  end

  test "insert_node cleans an untrusted node and gives it fresh ids", %{doc: doc, root: root} do
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)

    evil = %{
      "id" => p,
      "type" => "div",
      "props" => %{"tag" => "h1 onload=alert(1)"},
      "styles" => %{"base" => %{"display" => "block}</style>"}},
      "children" => [%{"id" => p, "type" => "heading", "props" => %{"level" => "h1 x"}}]
    }

    {:ok, doc, id} = Tree.insert_node(doc, evil, root, :inside)
    node = Tree.find(doc, id)
    refute id == p
    assert node["props"]["tag"] == "div"
    assert node["styles"] == %{}
    assert [%{"props" => %{"level" => "h2"}} = child] = node["children"]
    refute child["id"] == p
    assert Tree.find(doc, p)["type"] == "paragraph"

    assert {:error, _} = Tree.insert_node(doc, "nope", root, :inside)
    # No "children" key: repaired, not a crash later.
    assert {:ok, _, _} = Tree.insert_node(doc, %{"type" => "div"}, root, :inside)
  end

  test "a paste normalize would have to cut is refused whole; a bad position is refused",
       %{doc: doc, root: root} do
    chain =
      Enum.reduce(
        1..41,
        %{"type" => "paragraph"},
        &%{"type" => "div", "id" => "d#{&1}x", "children" => [&2]}
      )

    assert {:error, "this is too large or too deeply nested to paste"} =
             Tree.insert_node(doc, chain, root, :inside)

    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)

    assert {:error, "unknown position"} =
             Tree.insert_node(doc, %{"type" => "heading"}, p, :beside)
  end

  test "text cut at the limit does not keep a trailing newline", %{doc: doc, root: root} do
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)
    {:ok, doc} = Tree.put_props(doc, p, %{"text" => String.duplicate("a", 19_999) <> "\nZ"})
    refute String.ends_with?(Tree.find(doc, p)["props"]["text"], "\n")
  end

  test "nesting deeper than normalize keeps is refused", %{doc: doc, root: root} do
    {doc, deepest} =
      Enum.reduce(1..40, {doc, root}, fn _, {doc, parent} ->
        {:ok, doc, id} = Tree.insert(doc, "div", parent, :inside)
        {doc, id}
      end)

    assert {:error, "elements cannot be nested more than 40 deep"} =
             Tree.insert(doc, "paragraph", deepest, :inside)

    assert {:ok, _, _} = Tree.insert(doc, "paragraph", deepest, :after)
  end

  test "malformed props and styles are errors, not crashes", %{doc: doc, root: root} do
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)
    assert {:error, _} = Tree.put_props(doc, p, [%{"text" => "x"}])
    assert {:error, _} = Tree.replace_styles(doc, p, "base", ["margin", "0"])
  end

  test "trailing line breaks are dropped from text", %{doc: doc, root: root} do
    {:ok, doc, p} = Tree.insert(doc, "paragraph", root, :inside)
    {:ok, doc} = Tree.put_props(doc, p, %{"text" => "a\n\nb\n\n"})
    assert Tree.find(doc, p)["props"]["text"] == "a\n\nb"
  end

  describe "wrap, unwrap, convert, move_step" do
    setup %{doc: doc, root: root} do
      {:ok, doc, a} = Tree.insert(doc, "paragraph", root, :inside)
      {:ok, doc, b} = Tree.insert(doc, "heading", root, :inside)
      {:ok, doc, c} = Tree.insert(doc, "paragraph", root, :inside)
      {:ok, doc: doc, a: a, b: b, c: c}
    end

    defp child_ids(doc, id), do: Enum.map(Tree.find(doc, id)["children"], & &1["id"])

    test "wrap puts a div where the node was, and unwrap undoes it", ctx do
      {:ok, doc, w} = Tree.wrap(ctx.doc, ctx.b)
      assert child_ids(doc, ctx.root) == [ctx.a, w, ctx.c]
      assert child_ids(doc, w) == [ctx.b]
      assert Tree.find(doc, w)["type"] == "div"

      {:ok, doc, first} = Tree.unwrap(doc, w)
      assert first == ctx.b
      assert child_ids(doc, ctx.root) == [ctx.a, ctx.b, ctx.c]

      assert {:error, _} = Tree.wrap(doc, ctx.root)
      assert {:error, _} = Tree.unwrap(doc, ctx.root)
    end

    test "unwrap of an empty div just removes it", ctx do
      {:ok, doc, d} = Tree.insert(ctx.doc, "div", ctx.a, :after)
      assert {:ok, doc, nil} = Tree.unwrap(doc, d)
      assert Tree.find(doc, d) == nil
    end

    test "convert keeps id, styles and text", ctx do
      {:ok, doc} = Tree.put_props(ctx.doc, ctx.a, %{"text" => "Hello"})
      {:ok, doc} = Tree.put_style(doc, ctx.a, "base", "color", "red")
      {:ok, doc} = Tree.convert(doc, ctx.a, "heading")
      node = Tree.find(doc, ctx.a)
      assert node["type"] == "heading"
      assert node["props"] == %{"level" => "h2", "text" => "Hello"}
      assert node["styles"]["base"]["color"] == "red"

      {:ok, doc, d} = Tree.wrap(doc, ctx.b)
      assert {:error, _} = Tree.convert(doc, d, "paragraph")
      assert {:error, _} = Tree.convert(doc, ctx.root, "div")
      assert {:error, "unknown component"} = Tree.convert(doc, ctx.c, "nope")
    end

    test "move_step moves among siblings and stops at the ends", ctx do
      {:ok, doc} = Tree.move_step(ctx.doc, ctx.b, :up)
      assert child_ids(doc, ctx.root) == [ctx.b, ctx.a, ctx.c]
      {:ok, doc} = Tree.move_step(doc, ctx.b, :up)
      assert child_ids(doc, ctx.root) == [ctx.b, ctx.a, ctx.c]
      {:ok, doc} = Tree.move_step(doc, ctx.a, :down)
      assert child_ids(doc, ctx.root) == [ctx.b, ctx.c, ctx.a]
      assert {:error, _} = Tree.move_step(doc, ctx.root, :up)
    end
  end

  describe "normalize/1" do
    test "repairs ids, drops bad styles, keeps unknown components" do
      dirty = %{
        "root" => %{
          "id" => "rootid1",
          "type" => "root",
          "children" => [
            %{"id" => "same1", "type" => "paragraph", "props" => %{"text" => "a"}},
            %{"id" => "same1", "type" => "paragraph", "props" => %{"text" => "b"}},
            %{"id" => "BAD ID", "type" => "x.widget", "props" => %{"k" => 1}},
            %{"type" => "heading", "styles" => %{"base" => %{"color" => "red;}"}}},
            "junk"
          ]
        }
      }

      doc = Tree.normalize(dirty)
      ids = doc |> Tree.flatten() |> Enum.map(fn {n, _} -> n["id"] end)
      assert length(ids) == 5
      assert length(Enum.uniq(ids)) == 5
      assert Enum.all?(ids, &Tree.valid_id?/1)

      [_, _, widget, heading] = doc["root"]["children"]
      assert widget["type"] == "x.widget"
      assert widget["props"] == %{"k" => 1}
      assert heading["styles"] == %{}
      assert heading["props"]["level"] == "h2"
    end

    test "a leaf loses children; a non-root top node is wrapped; garbage becomes a blank page" do
      doc =
        Tree.normalize(%{
          "root" => %{"type" => "paragraph", "children" => [%{"type" => "div"}]}
        })

      assert doc["root"]["type"] == "root"
      assert [%{"type" => "paragraph", "children" => []}] = doc["root"]["children"]

      assert %{"root" => %{"type" => "root", "children" => []}} = Tree.normalize("garbage")
    end

    test "a child its parent does not accept is dropped; unknown types are kept" do
      doc =
        Tree.normalize(%{
          "root" => %{
            "type" => "root",
            "children" => [
              %{"type" => "root", "children" => [%{"type" => "paragraph"}]},
              %{"type" => "div", "children" => [%{"type" => "root"}, %{"type" => "x.card"}]},
              %{"type" => "x.widget", "children" => [%{"type" => "paragraph"}]}
            ]
          }
        })

      assert [div, widget] = doc["root"]["children"]
      assert [%{"type" => "x.card"}] = div["children"]
      assert [%{"type" => "paragraph"}] = widget["children"]
    end

    test "is stable on its own output" do
      doc = Templates.build("starter") |> Tree.normalize()
      assert Tree.normalize(doc) == doc
    end
  end
end
