defmodule PhoenixKitVisualBuilder.Renderer do
  @moduledoc """
  Turns a document into HTML and CSS. The editor's canvas and the public
  page call the same function, so what the canvas shows is what the page
  serves.

  Every node renders with the class `vb-n-<id>`, and the root also with
  `vb-doc`. Rules are written as `.vb-doc .vb-n-<id>` (the root's as
  `.vb-doc.vb-n-<id>`), which outranks the baseline below and a host's
  element resets (Tailwind's preflight, for one), while staying a single
  class deep for anything more specific a host wants to add.

  The baseline gives headings and paragraphs the same look everywhere:
  margins zeroed (spacing belongs to the containers' `gap` and padding),
  a type scale for `h1`-`h6`, `box-sizing: border-box` throughout.

  Targets:

    * `:page` - the public page: classes only
    * `:editor` - the canvas: adds `data-vb-id` / `data-vb-type` to every
      node, `data-vb-container` to containers (`data-vb-empty` when they have
      no children yet), `data-vb-text` to nodes with inline-editable text,
      and a placeholder for a
      node whose component is not installed (the public page leaves it out)
  """

  alias PhoenixKitVisualBuilder.Breakpoints
  alias PhoenixKitVisualBuilder.Components
  alias PhoenixKitVisualBuilder.Style

  @baseline """
  .vb-doc{box-sizing:border-box}\
  .vb-doc *,.vb-doc *::before,.vb-doc *::after{box-sizing:inherit}\
  .vb-doc :is(h1,h2,h3,h4,h5,h6,p){margin:0}\
  .vb-doc :is(h1,h2,h3,h4,h5,h6){font-weight:700;line-height:1.2}\
  .vb-doc h1{font-size:2.5rem}.vb-doc h2{font-size:2rem}.vb-doc h3{font-size:1.75rem}\
  .vb-doc h4{font-size:1.5rem}.vb-doc h5{font-size:1.25rem}.vb-doc h6{font-size:1rem}\
  """

  @type target :: :page | :editor
  @type result :: %{html: String.t(), css: String.t()}

  @doc "The baseline stylesheet every document gets."
  @spec baseline() :: String.t()
  def baseline, do: @baseline

  @doc "Renders `doc` for `target` (default `:page`)."
  @spec render(map(), keyword()) :: result()
  def render(%{"root" => root} = doc, opts \\ []) do
    target = Keyword.get(opts, :target, :page)
    ctx = context(target)

    %{
      html: root |> render_node(ctx) |> IO.iodata_to_binary(),
      css: stylesheet(doc, target)
    }
  end

  # "Hide on Tablet": exactly that breakpoint's screens. On the canvas a
  # hidden element stays, faded, so it can still be selected and shown.
  defp hidden_rules(%{"root" => root}, target) do
    decl =
      if target == :editor,
        do: "opacity:.35!important;outline:1px dashed #94a3b8!important;outline-offset:-1px",
        else: "display:none!important"

    root
    |> collect()
    |> Enum.reject(&(&1["id"] == root["id"]))
    |> Enum.flat_map(fn node -> Enum.map(node["hidden"] || [], &{&1, node["id"]}) end)
    |> Enum.filter(fn {bp, _} -> Breakpoints.valid?(bp) end)
    |> Enum.group_by(fn {bp, _} -> bp end, fn {_, id} -> ".vb-doc .vb-n-" <> id end)
    |> Enum.sort_by(fn {bp, _} -> Enum.find_index(Breakpoints.keys(), &(&1 == bp)) end)
    |> Enum.map_join(fn {bp, selectors} ->
      "@media " <>
        Breakpoints.only_query(bp) <> "{" <> Enum.join(selectors, ",") <> "{" <> decl <> "}}"
    end)
  end

  @doc """
  Just the CSS of `doc`: baseline, variables, every node's rules, then the
  visibility rules (`target` as for `render/2`).
  """
  @spec stylesheet(map(), :page | :editor) :: String.t()
  def stylesheet(%{"root" => root} = doc, target \\ :page) do
    root_id = root["id"]

    rules =
      root
      |> collect()
      |> Enum.map(fn %{"id" => id, "styles" => styles} ->
        selector = if id == root_id, do: ".vb-doc.vb-n-" <> id, else: ".vb-doc .vb-n-" <> id
        {selector, styles}
      end)

    @baseline <>
      vars_rule(Map.get(doc, "vars", %{})) <> Style.stylesheet(rules) <> hidden_rules(doc, target)
  end

  defp vars_rule(vars) when map_size(vars) == 0, do: ""

  defp vars_rule(vars) do
    decls =
      vars
      |> Enum.sort()
      |> Enum.map_join(";", fn {name, value} -> "--vb-" <> name <> ":" <> value end)

    ".vb-doc{" <> decls <> "}"
  end

  defp collect(node), do: [node | Enum.flat_map(node["children"], &collect/1)]

  defp context(target) do
    %{
      target: target,
      attrs: &attrs(&1, target),
      escape: &escape/1,
      text: &text/1
    }
  end

  defp render_node(node, ctx) do
    case Components.get(node["type"]) do
      nil ->
        unknown(node, ctx)

      mod ->
        children = Enum.map(node["children"], &render_node(&1, ctx))
        mod.render(node, children, ctx)
    end
  end

  defp unknown(_node, %{target: :page}), do: []

  defp unknown(node, ctx) do
    [
      "<div",
      ctx.attrs.(node),
      " data-vb-unknown>",
      escape("Component not installed: " <> to_string(node["type"])),
      "</div>"
    ]
  end

  defp attrs(node, target) do
    class = if node["type"] == "root", do: "vb-doc vb-n-", else: "vb-n-"
    base = [~s( class="), class, node["id"], ~s(")]

    case target do
      :page ->
        base

      :editor ->
        [
          base,
          ~s( data-vb-id="),
          node["id"],
          ~s(" data-vb-type="),
          escape(node["type"]),
          ~s("),
          editor_flags(node, Components.get(node["type"]))
        ]
    end
  end

  defp editor_flags(_node, nil), do: []

  defp editor_flags(node, mod) do
    container? = mod.children() != :none

    [
      if(container?, do: " data-vb-container", else: ""),
      if(container? and node["children"] == [], do: " data-vb-empty", else: ""),
      if(mod.text_prop(), do: " data-vb-text", else: "")
    ]
  end

  @doc "HTML-escapes text."
  @spec escape(term()) :: iodata()
  def escape(nil), do: ""

  def escape(text),
    do: text |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  @doc "HTML-escapes plain text and turns its line breaks into `<br>`."
  @spec text(term()) :: iodata()
  def text(nil), do: ""

  def text(value) do
    value
    |> to_string()
    |> String.split("\n")
    |> Enum.map(&escape/1)
    |> Enum.intersperse("<br>")
  end
end
