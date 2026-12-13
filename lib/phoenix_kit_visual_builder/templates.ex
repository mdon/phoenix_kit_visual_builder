defmodule PhoenixKitVisualBuilder.Templates do
  @moduledoc """
  Starting points for a new document. Each builds a fresh tree (new ids
  every time) out of the registered components, so a template never holds
  anything the editor could not have made.
  """

  alias PhoenixKitVisualBuilder.Tree

  @doc "The templates a new page can start from: `{key, label, description}`."
  @spec list() :: [{String.t(), String.t(), String.t()}]
  def list do
    [
      {"starter", "Starter page",
       "A hero and a three-column feature grid, to see Grid and Flexbox at work."},
      {"blank", "Blank page", "An empty page."}
    ]
  end

  @doc "The document for template `key` (an unknown key gives the blank page)."
  @spec build(String.t()) :: map()
  def build("starter"), do: starter()
  def build(_key), do: Tree.new_document()

  defp starter do
    doc = Tree.new_document()
    root_id = doc["root"]["id"]

    {:ok, doc} =
      Enum.reduce(
        [
          {"primary", "#4f46e5"},
          {"text", "#111827"},
          {"muted", "#4b5563"},
          {"surface", "#f8fafc"}
        ],
        {:ok, doc},
        fn {name, value}, {:ok, doc} -> Tree.put_var(doc, name, value) end
      )

    {:ok, doc} =
      Tree.put_style(doc, root_id, "base", "color", "var(--vb-text)")

    # Hero
    {:ok, doc, hero} = Tree.insert(doc, "div", root_id, :inside)
    {:ok, doc} = Tree.put_props(doc, hero, %{"tag" => "section"})

    doc =
      styles(doc, hero, "base", %{
        "align-items" => "center",
        "text-align" => "center",
        "gap" => "24px",
        "padding" => "96px 24px",
        "background-image" => "linear-gradient(135deg, #eef2ff, #fdf2f8)"
      })

    doc = styles(doc, hero, "mobile", %{"padding" => "56px 16px"})

    {:ok, doc, h1} = Tree.insert(doc, "heading", hero, :inside)
    {:ok, doc} = Tree.put_props(doc, h1, %{"level" => "h1", "text" => "Build pages visually"})

    doc =
      styles(doc, h1, "base", %{
        "font-size" => "56px",
        "max-width" => "800px",
        "letter-spacing" => "-0.02em"
      })

    doc = styles(doc, h1, "tablet", %{"font-size" => "44px"})
    doc = styles(doc, h1, "mobile", %{"font-size" => "34px"})

    {:ok, doc, lead} = Tree.insert(doc, "paragraph", hero, :inside)

    {:ok, doc} =
      Tree.put_props(doc, lead, %{
        "text" =>
          "Assemble sections from containers, headings and text. Lay them out with CSS Grid and Flexbox, tune every breakpoint, and publish when it looks right."
      })

    doc =
      styles(doc, lead, "base", %{
        "font-size" => "20px",
        "max-width" => "640px",
        "color" => "var(--vb-muted)"
      })

    # Features grid
    {:ok, doc, features} = Tree.insert(doc, "div", root_id, :inside)
    {:ok, doc} = Tree.put_props(doc, features, %{"tag" => "section"})

    doc =
      styles(doc, features, "base", %{
        "display" => "grid",
        "grid-template-columns" => "repeat(3, 1fr)",
        "gap" => "24px",
        "padding" => "64px 24px",
        "max-width" => "1200px",
        "width" => "100%",
        "margin" => "0 auto"
      })

    {:ok, doc} = Tree.put_style(doc, features, "base", "flex-direction", nil)
    doc = styles(doc, features, "tablet", %{"grid-template-columns" => "1fr 1fr"})
    doc = styles(doc, features, "mobile", %{"grid-template-columns" => "1fr"})

    doc =
      [
        {"Grid", "Columns, rows, spans and areas, set per breakpoint."},
        {"Flexbox", "Direction, wrapping, alignment and gaps on any container."},
        {"Responsive",
         "Desktop first: change a value on tablet or mobile and only that screen changes."}
      ]
      |> Enum.reduce(doc, fn {title, body}, doc ->
        {:ok, doc, card} = Tree.insert(doc, "div", features, :inside)

        doc =
          styles(doc, card, "base", %{
            "gap" => "8px",
            "padding" => "24px",
            "border-radius" => "16px",
            "background-color" => "var(--vb-surface)",
            "border-width" => "1px",
            "border-style" => "solid",
            "border-color" => "#e5e7eb"
          })

        {:ok, doc, h3} = Tree.insert(doc, "heading", card, :inside)
        {:ok, doc} = Tree.put_props(doc, h3, %{"level" => "h3", "text" => title})
        doc = styles(doc, h3, "base", %{"font-size" => "22px", "color" => "var(--vb-primary)"})

        {:ok, doc, p} = Tree.insert(doc, "paragraph", card, :inside)
        {:ok, doc} = Tree.put_props(doc, p, %{"text" => body})
        styles(doc, p, "base", %{"color" => "var(--vb-muted)"})
      end)

    doc
  end

  defp styles(doc, id, breakpoint, decls) do
    Enum.reduce(decls, doc, fn {prop, value}, doc ->
      {:ok, doc} = Tree.put_style(doc, id, breakpoint, prop, value)
      doc
    end)
  end
end
