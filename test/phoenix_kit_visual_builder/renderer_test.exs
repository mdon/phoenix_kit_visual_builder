defmodule PhoenixKitVisualBuilder.RendererTest do
  use ExUnit.Case, async: true

  alias PhoenixKitVisualBuilder.Renderer
  alias PhoenixKitVisualBuilder.Tree

  setup do
    doc = Tree.new_document()
    root = doc["root"]["id"]
    {:ok, doc, div} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc, p} = Tree.insert(doc, "paragraph", div, :inside)
    {:ok, doc} = Tree.put_props(doc, p, %{"text" => "<b>hi</b>\nthere & \"you\""})
    {:ok, doc, empty} = Tree.insert(doc, "div", root, :inside)
    {:ok, doc} = Tree.put_props(doc, div, %{"tag" => "section"})
    {:ok, doc: doc, root: root, div: div, p: p, empty: empty}
  end

  test "text is escaped and line breaks become <br>", %{doc: doc, p: p} do
    %{html: html} = Renderer.render(doc)

    assert html =~
             ~s(<p class="vb-n-#{p}">&lt;b&gt;hi&lt;/b&gt;<br>there &amp; &quot;you&quot;</p>)
  end

  test "the page carries classes only; the editor adds its markers", ctx do
    %{html: page} = Renderer.render(ctx.doc, target: :page)
    refute page =~ "data-vb"
    assert page =~ ~s(<section class="vb-n-#{ctx.div}">)
    assert page =~ ~s(<div class="vb-doc vb-n-#{ctx.root}">)

    %{html: editor} = Renderer.render(ctx.doc, target: :editor)
    assert editor =~ ~s(data-vb-id="#{ctx.p}" data-vb-type="paragraph" data-vb-text)

    assert editor =~
             ~s(data-vb-id="#{ctx.empty}" data-vb-type="div" data-vb-container data-vb-empty)

    refute editor =~
             ~s(data-vb-id="#{ctx.div}" data-vb-type="div" data-vb-container data-vb-empty)
  end

  test "rules are scoped under .vb-doc and media blocks follow base", %{
    doc: doc,
    root: root,
    div: div
  } do
    {:ok, doc} = Tree.put_style(doc, div, "mobile", "display", "grid")
    {:ok, doc} = Tree.put_var(doc, "brand", "#123")
    css = Renderer.stylesheet(doc)

    assert css =~ ".vb-doc.vb-n-#{root}{"
    assert css =~ ".vb-doc{--vb-brand:#123}"
    assert css =~ "@media (max-width:767px){.vb-doc .vb-n-#{div}{display:grid}}"
    assert css |> String.split("@media") |> hd() =~ ".vb-doc .vb-n-#{div}{"
  end

  test "an unknown component shows a placeholder in the editor and nothing on the page" do
    doc =
      Tree.normalize(%{
        "root" => %{"type" => "root", "children" => [%{"id" => "unk1", "type" => "gone.widget"}]}
      })

    assert Renderer.render(doc, target: :editor).html =~ "Component not installed: gone.widget"
    refute Renderer.render(doc).html =~ "gone.widget"
  end
end
