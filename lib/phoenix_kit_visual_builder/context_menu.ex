defmodule PhoenixKitVisualBuilder.ContextMenu do
  @moduledoc """
  The editor's right-click menus: what is offered where, and what each
  choice does to the document.

  The editor asks for a menu with `build/2` when something is right-clicked
  (or long-pressed, or the menu key is pressed) and renders the result; the
  choice comes back through `run/5`, which turns it into the same tree
  operations the rest of the editor uses, so undo, redo and saving keep
  working.

  ## Where

  The `target` given to `build/2`:

    * `%{"surface" => "node", "id" => id, "zone" => zone}` - an element on
      the canvas, a layers row or a breadcrumb item. `zone` is where on the
      element the pointer was: `"body"`, an edge (`"top"`, `"right"`,
      `"bottom"`, `"left"`) or a corner (`"top-left"`, `"top-right"`,
      `"bottom-right"`, `"bottom-left"`). Edges offer that side's padding,
      margin and border; corners that corner's radius. The element's own
      actions follow in every zone.
    * `%{"surface" => "palette", "type" => type}` - a palette tile: insert
      it relative to the selection.
    * `%{"surface" => "prop", "prop" => prop}` - an inspector property of
      the selected element: reset, copy, paste, move to Desktop.

  ## Items

  A menu is `%{"title" => …, "context" => …, "breakpoint" => …, "items" => […]}`.
  An item is a map with `"label"` and either `"action"` (with `"args"`) or
  `"items"` (a submenu), and optionally `"hint"` (shown on the right),
  `"checked"`, `"disabled"`, `"danger"`, `"kbd"` and `"preview"` (the box
  area to tint while the item is focused: `%{"area" => "padding" | "margin"
  | "border", "sides" => [...]}`). `%{"sep" => true}` separates groups.

  Components add their own items with the optional `menu_items/2` callback
  (see `PhoenixKitVisualBuilder.Component`); every `:select` prop field
  becomes a submenu on its own.
  """

  use Gettext, backend: PhoenixKitVisualBuilder.Gettext

  alias PhoenixKitVisualBuilder.{Breakpoints, Components, Style, StyleSchema, Tree}

  @edges ~w(top right bottom left)
  @border_parts ~w(border-width border-style border-color)
  @corners ~w(top-left top-right bottom-right bottom-left)

  @space_presets ~w(0 4px 8px 12px 16px 24px 32px 48px 64px)
  @radius_presets ~w(0 4px 8px 12px 16px 24px 9999px 50%)
  @border_presets ["none", "1px solid", "2px solid", "4px solid", "1px dashed"]

  @typedoc "What the menu was opened on; see the moduledoc."
  @type target :: map()

  @typedoc """
  The editor state a menu reads: the document, the selected id, the
  breakpoint being edited, and whether there is something to paste.
  """
  @type state :: %{
          required(:tree) => map(),
          required(:selected) => String.t(),
          required(:breakpoint) => String.t(),
          optional(:has_clipboard) => boolean(),
          optional(:style_clipboard) => map() | nil,
          optional(:value_clipboard) => map() | nil,
          optional(:can_undo) => boolean(),
          optional(:can_redo) => boolean(),
          optional(:demo) => boolean()
        }

  # ── building ────────────────────────────────────────────────────────

  @doc "The menu for `target`, or `nil` when there is nothing to offer."
  @spec build(state(), target()) :: map() | nil
  def build(state, %{"surface" => "node", "id" => id} = target) when is_binary(id) do
    case Tree.find(state.tree, id) do
      nil -> nil
      %{"type" => "root"} = node -> menu(state, node, nil, root_items(state, node))
      node -> node_menu(state, node, zone(target["zone"]))
    end
  end

  def build(state, %{"surface" => "palette", "type" => type}) when is_binary(type) do
    with mod when not is_nil(mod) <- Components.get(type),
         true <- mod.insertable?(),
         %{} = node <- Tree.find(state.tree, state.selected) do
      %{
        "title" => mod.label(),
        "context" => gettext("Add relative to %{name}", name: name(node)),
        "items" => palette_items(state, node, type)
      }
    else
      _ -> nil
    end
  end

  def build(state, %{"surface" => "prop", "prop" => prop}) when is_binary(prop) do
    with true <- StyleSchema.allowed_property?(prop),
         %{} = node <- Tree.find(state.tree, state.selected) do
      %{
        "title" => prop,
        "context" => name(node),
        "breakpoint" => breakpoint_note(state.breakpoint),
        "items" => prop_items(state, node, prop)
      }
    else
      _ -> nil
    end
  end

  def build(_state, _target), do: nil

  defp zone(zone) when zone in @edges, do: {:edge, zone}
  defp zone(zone) when zone in @corners, do: {:corner, zone}
  defp zone(_), do: :body

  defp node_menu(state, node, zone) do
    zone_items =
      case zone do
        :body -> []
        {:edge, side} -> edge_items(state, node, side) ++ [sep()]
        {:corner, corner} -> corner_items(state, node, corner) ++ [sep()]
      end

    menu(state, node, zone, zone_items ++ element_items(state, node))
  end

  defp menu(state, node, zone, items) do
    %{
      "title" => name(node),
      "context" => zone_label(zone),
      "breakpoint" => breakpoint_note(state.breakpoint),
      "items" => items
    }
  end

  defp zone_label(nil), do: nil
  defp zone_label(:body), do: nil
  defp zone_label({:edge, side}), do: gettext("%{side} edge", side: side_name(side))
  defp zone_label({:corner, corner}), do: gettext("%{corner} corner", corner: corner_name(corner))

  defp side_name("top"), do: gettext("Top")
  defp side_name("right"), do: gettext("Right")
  defp side_name("bottom"), do: gettext("Bottom")
  defp side_name("left"), do: gettext("Left")

  defp corner_name("top-left"), do: gettext("Top-left")
  defp corner_name("top-right"), do: gettext("Top-right")
  defp corner_name("bottom-right"), do: gettext("Bottom-right")
  defp corner_name("bottom-left"), do: gettext("Bottom-left")

  # Style changes apply at this breakpoint and the narrower ones.
  defp breakpoint_note(bp) do
    narrower =
      Breakpoints.all()
      |> Enum.drop_while(&(&1.key != bp))
      |> Enum.drop(1)
      |> Enum.map(& &1.label)

    label = Breakpoints.get(bp).label

    cond do
      bp == Breakpoints.base() ->
        gettext("Styles: %{bp}, all screens", bp: label)

      narrower == [] ->
        gettext("Styles: %{bp} only", bp: label)

      true ->
        gettext("Styles: %{bp} and %{narrower}", bp: label, narrower: Enum.join(narrower, ", "))
    end
  end

  # ── element ─────────────────────────────────────────────────────────

  defp element_items(state, node) do
    mod = Components.get(node["type"])
    parent = Tree.parent(state.tree, node["id"])

    component_items(state, node, mod, parent) ++
      [
        insert_menu(node, parent),
        sep(),
        item(gettext("Duplicate"), "duplicate", %{}, kbd: "Ctrl+D"),
        item(gettext("Cut"), "cut", %{}, kbd: "Ctrl+X"),
        item(gettext("Copy"), "copy", %{}, kbd: "Ctrl+C"),
        paste_menu(state, node),
        sep(),
        styles_menu(state, node),
        hide_item(state, node),
        structure_menu(node, parent),
        ancestors_menu(state, node),
        sep(),
        item(gettext("Delete"), "delete", %{}, kbd: "Del", danger: true)
      ]
  end

  defp component_items(_state, _node, nil, _parent), do: []

  defp component_items(state, node, mod, parent) do
    text =
      if mod.text_prop(),
        do: [item(gettext("Edit text"), "edit_text", %{}, kbd: gettext("Double-click"))],
        else: []

    select_props =
      for %{kind: :select} = field <- mod.prop_fields(), do: select_menu(node, field)

    background =
      if Components.container?(node["type"]), do: [background_menu(state, node)], else: []

    items =
      text ++
        select_props ++
        Components.menu_items(mod, node, state.breakpoint) ++
        background ++ convert_menu(node, mod, parent)

    if items == [], do: [], else: items ++ [sep()]
  end

  # A `:select` prop field becomes a submenu with the current value checked.
  defp select_menu(node, %{key: key, label: label, options: options}) do
    current = node["props"][key]

    items =
      Enum.map(options, fn {option_label, value} ->
        item(option_label, "prop", %{"key" => key, "value" => value}, checked: current == value)
      end)

    submenu(label, items, hint: option_label(options, current))
  end

  defp convert_menu(node, mod, parent) do
    case convert_targets(node, mod, parent) do
      [] ->
        []

      targets ->
        [
          submenu(
            gettext("Turn into"),
            Enum.map(targets, &item(&1.label(), "convert", %{"type" => &1.type()}))
          )
        ]
    end
  end

  defp option_label(options, value) do
    Enum.find_value(options, fn {label, v} -> if v == value, do: label end)
  end

  # Text turns into text, containers into containers: nothing is lost.
  defp convert_targets(_node, nil, _parent), do: []
  defp convert_targets(_node, _mod, nil), do: []

  defp convert_targets(node, mod, parent) do
    text? = mod.text_prop() != nil
    container? = Components.container?(node["type"])

    Enum.filter(Components.all(), fn other ->
      other.type() != node["type"] and other.insertable?() and
        other.text_prop() != nil == text? and
        Components.container?(other.type()) == container? and
        Components.accepts?(parent["type"], other.type())
    end)
  end

  defp insert_menu(node, parent) do
    inside =
      if Components.container?(node["type"]),
        do: insertable(node["type"], "inside"),
        else: []

    around = if parent, do: insertable(parent["type"], nil), else: []

    groups =
      [
        {gettext("Inside, at the end"), inside, "inside"},
        {gettext("Before"), around, "before"},
        {gettext("After"), around, "after"}
      ]
      |> Enum.reject(fn {_, list, _} -> list == [] end)
      |> Enum.flat_map(fn {heading, list, position} ->
        [heading(heading) | Enum.map(list, &insert_item(&1, position))]
      end)

    submenu(gettext("Insert"), groups, disabled: groups == [])
  end

  defp insertable(parent_type, _position) do
    Enum.filter(
      Components.all(),
      &(&1.insertable?() and Components.accepts?(parent_type, &1.type()))
    )
  end

  defp insert_item(mod, position) do
    item(mod.label(), "insert", %{"type" => mod.type(), "position" => position})
  end

  defp paste_menu(state, node) do
    has = Map.get(state, :has_clipboard, false)
    container? = Components.container?(node["type"])

    items =
      [
        container? && item(gettext("Inside, at the end"), "paste", %{"position" => "inside"}),
        node["type"] != "root" && item(gettext("After"), "paste", %{"position" => "after"}),
        node["type"] != "root" && item(gettext("Before"), "paste", %{"position" => "before"})
      ]
      |> Enum.filter(& &1)

    submenu(gettext("Paste"), items, kbd: "Ctrl+V", disabled: not has or items == [])
  end

  defp styles_menu(state, node) do
    bp = Breakpoints.get(state.breakpoint).label
    own = get_in(node, ["styles", state.breakpoint]) || %{}
    clip = Map.get(state, :style_clipboard)

    submenu(gettext("Styles"), [
      item(gettext("Copy %{bp} styles", bp: bp), "copy_styles", %{}, disabled: own == %{}),
      item(gettext("Replace %{bp} styles with copied", bp: bp), "paste_styles", %{},
        disabled: clip == nil,
        hint: clip && gettext("from %{bp}", bp: Breakpoints.get(clip.bp).label)
      ),
      item(gettext("Clear styles on %{bp}", bp: bp), "clear_styles", %{},
        disabled: own == %{},
        danger: true
      )
    ])
  end

  # Elementor's "Hide on Mobile": each screen size on its own, without
  # touching the element's display (showing it again restores its layout).
  defp hide_item(_state, node) do
    hidden = node["hidden"] || []

    items =
      Enum.map(Breakpoints.all(), fn bp ->
        on? = bp.key in hidden

        item(
          gettext("Show on %{bp}", bp: bp.label),
          "hide",
          %{"bp" => bp.key, "hidden" => not on?},
          checked: not on?
        )
      end)

    hint =
      case hidden do
        [] ->
          nil

        list ->
          gettext("hidden on %{bps}", bps: Enum.map_join(list, ", ", &Breakpoints.get(&1).label))
      end

    submenu(gettext("Visibility"), items, hint: hint)
  end

  @backgrounds [
    {"White", "#ffffff"},
    {"Light grey", "#f8fafc"},
    {"Soft indigo", "#eef2ff"},
    {"Dark", "#0f172a"},
    {"Transparent", "transparent"}
  ]

  defp background_menu(state, node) do
    current = effective(node["styles"] || %{}, state.breakpoint, "background-color")

    items =
      Enum.map(@backgrounds, fn {label, value} ->
        item(label, "style", %{"set" => %{"background-color" => value}},
          hint: value,
          checked: current == value
        )
      end) ++
        [
          sep(),
          item(gettext("Custom…"), "inspect", %{
            "group" => "background",
            "prop" => "background-color"
          })
        ]

    submenu(gettext("Background"), items, hint: current)
  end

  defp structure_menu(node, parent) do
    siblings = if parent, do: Enum.map(parent["children"], & &1["id"]), else: []
    index = Enum.find_index(siblings, &(&1 == node["id"]))
    # A box whose component is not installed can be unwrapped too.
    unwrappable? = Components.container?(node["type"]) or Components.get(node["type"]) == nil

    can_unwrap =
      unwrappable? and parent != nil and
        Enum.all?(node["children"], &Components.accepts?(parent["type"], &1["type"]))

    submenu(gettext("Arrange"), [
      item(gettext("Move up"), "move", %{"dir" => "up"}, disabled: index in [nil, 0]),
      item(gettext("Move down"), "move", %{"dir" => "down"},
        disabled: index == nil or index == length(siblings) - 1
      ),
      sep(),
      item(gettext("Wrap in Div"), "wrap", %{},
        disabled: not (parent != nil and Components.accepts?(parent["type"], "div"))
      ),
      item(gettext("Unwrap (keep children)"), "unwrap", %{}, disabled: not can_unwrap)
    ])
  end

  # Elements can hide their parents completely: reach them from here.
  defp ancestors_menu(state, node) do
    ancestors =
      state.tree
      |> Tree.path(node["id"])
      |> Enum.drop(-1)
      |> Enum.reverse()

    items =
      Enum.map(ancestors, fn id ->
        ancestor = Tree.find(state.tree, id)
        item(name(ancestor), "retarget", %{"id" => id})
      end)

    submenu(gettext("Select parent"), items, disabled: items == [])
  end

  defp root_items(state, root) do
    sections = [
      item(gettext("Add section"), "add_section", %{}),
      submenu(
        gettext("Add element"),
        Enum.map(insertable(root["type"], "inside"), &insert_item(&1, "inside"))
      ),
      paste_menu(state, root),
      sep(),
      item(gettext("Undo"), "undo", %{},
        kbd: "Ctrl+Z",
        disabled: not Map.get(state, :can_undo, false)
      ),
      item(gettext("Redo"), "redo", %{},
        kbd: "Ctrl+Shift+Z",
        disabled: not Map.get(state, :can_redo, false)
      ),
      sep(),
      background_menu(state, root),
      styles_menu(state, root),
      item(gettext("Page settings"), "page_settings", %{})
    ]

    sections
  end

  # ── edges and corners ───────────────────────────────────────────────

  defp edge_items(state, node, side) do
    styles = node["styles"] || %{}
    bp = state.breakpoint

    [
      box_menu(
        gettext("Padding · inside"),
        "padding",
        side,
        styles,
        bp,
        @space_presets,
        %{"area" => "padding", "sides" => [side]}
      ),
      box_menu(
        gettext("Margin · outside"),
        "margin",
        side,
        styles,
        bp,
        if(side in ~w(left right), do: @space_presets ++ ["auto"], else: @space_presets),
        %{"area" => "margin", "sides" => [side]}
      ),
      box_menu(
        gettext("Border"),
        "border",
        side,
        styles,
        bp,
        @border_presets,
        %{"area" => "border", "sides" => [side]}
      )
    ]
  end

  defp corner_items(state, node, corner) do
    styles = node["styles"] || %{}
    bp = state.breakpoint
    [vertical, horizontal] = String.split(corner, "-")

    [
      box_menu(
        gettext("Corner radius"),
        "border-radius",
        corner,
        styles,
        bp,
        @radius_presets,
        %{"area" => "radius", "sides" => [corner]}
      ),
      both_sides_menu(gettext("Padding · inside"), "padding", [vertical, horizontal], styles, bp),
      both_sides_menu(gettext("Margin · outside"), "margin", [vertical, horizontal], styles, bp),
      clip_item(styles, bp)
    ]
  end

  defp clip_item(styles, bp) do
    on? = effective(styles, bp, "overflow") == "hidden"
    own? = get_in(styles, [bp, "overflow"]) == "hidden"

    # Off: drop our own value, or override an inherited one.
    value =
      cond do
        not on? ->
          "hidden"

        own? and Map.get(Style.effective(Map.delete(styles, bp), bp), "overflow") != "hidden" ->
          ""

        true ->
          "visible"
      end

    item(gettext("Clip content to the corners"), "style", %{"set" => %{"overflow" => value}},
      checked: on?
    )
  end

  # One side (or corner) of a four-sided property: presets, "all sides",
  # reset at this breakpoint, and "Custom…" in the inspector.
  defp box_menu(label, shorthand, side, styles, bp, presets, preview) do
    longhand = longhand(shorthand, side)
    current = side_value(styles, bp, shorthand, side)
    own_longhand? = match?({:own, _}, Style.source(styles, bp, longhand))

    presets =
      Enum.map(presets, fn value ->
        item(preset_label(value), "style", %{"set" => %{longhand => value}},
          checked: current_value(current) == value
        )
      end)

    all_label =
      if shorthand == "border-radius",
        do: gettext("Use on all corners"),
        else: gettext("Use on all sides")

    extra = [
      sep(),
      item(all_label, "style", %{"set" => all_sides(shorthand, current_value(current))},
        disabled: current_value(current) in [nil, ""],
        hint: current_value(current)
      ),
      item(gettext("Reset this side"), "style", %{"set" => %{longhand => ""}},
        disabled: not own_longhand?,
        hint: reset_hint(styles, bp, shorthand, side)
      ),
      item(gettext("Custom…"), "inspect", %{"group" => group_of(shorthand), "prop" => longhand})
    ]

    submenu(label, presets ++ extra, hint: value_hint(current), preview: preview)
  end

  defp both_sides_menu(label, shorthand, sides, styles, bp) do
    longhands = Enum.map(sides, &longhand(shorthand, &1))
    names = Enum.map_join(sides, " + ", &side_name/1)

    items =
      Enum.map(@space_presets, fn value ->
        item(value, "style", %{"set" => Map.new(longhands, &{&1, value})})
      end)

    submenu("#{label} · #{names}", items,
      preview: %{"area" => area_of(shorthand), "sides" => sides},
      hint:
        sides
        |> Enum.map(&current_value(side_value(styles, bp, shorthand, &1)))
        |> Enum.map_join(" ", &(&1 || "–"))
    )
  end

  defp preset_label("9999px"), do: gettext("9999px · pill")
  defp preset_label("50%"), do: gettext("50% · ellipse")
  defp preset_label(value), do: value

  defp area_of("padding"), do: "padding"
  defp area_of("margin"), do: "margin"

  defp group_of("border-radius"), do: "border"
  defp group_of("border"), do: "border"
  defp group_of(_), do: "spacing"

  defp sides_of("border-radius"), do: @corners
  defp sides_of(_), do: @edges

  @doc false
  def longhand("border-radius", "top-left"), do: "border-top-left-radius"
  def longhand("border-radius", "top-right"), do: "border-top-right-radius"
  def longhand("border-radius", "bottom-right"), do: "border-bottom-right-radius"
  def longhand("border-radius", "bottom-left"), do: "border-bottom-left-radius"
  def longhand(shorthand, side), do: shorthand <> "-" <> side

  # "All sides": the shorthand, with this breakpoint's own longhands cleared
  # (they are written after the shorthand and would win).
  defp all_sides(shorthand, value) do
    shorthand
    |> sides_of()
    |> Map.new(&{longhand(shorthand, &1), ""})
    |> Map.merge(if shorthand == "border", do: Map.new(@border_parts, &{&1, ""}), else: %{})
    |> Map.put(shorthand, all_value(shorthand, value || ""))
  end

  # One corner's `8px 4px` (horizontal, vertical) is `8px / 4px` for all four.
  defp all_value("border-radius", value) do
    case split_top_level(value) do
      [h, v] -> h <> " / " <> v
      _ -> value
    end
  end

  defp all_value(_shorthand, value), do: value

  @doc """
  The value of one side of a four-sided property at `bp`, after
  inheritance, and where it comes from: `{value, :own | {:inherited, bp}}`,
  or `nil` when nothing sets it. A side set by a shorthand is read out of
  the shorthand (`padding: 8px 16px` gives `16px` on the right).
  """
  @spec side_value(map(), String.t(), String.t(), String.t()) ::
          {String.t(), :own | {:inherited, String.t()}} | nil
  def side_value(styles, bp, "border", side), do: border_side(styles, bp, side)

  def side_value(styles, bp, shorthand, side) do
    longhand = longhand(shorthand, side)

    # The nearest breakpoint that says anything about this side wins; at one
    # breakpoint a longhand beats the shorthand.
    Enum.find_value([bp | Breakpoints.ancestors(bp)], fn at ->
      decls = Map.get(styles, at, %{})
      origin = if at == bp, do: :own, else: {:inherited, at}

      cond do
        Map.has_key?(decls, longhand) -> {decls[longhand], origin}
        Map.has_key?(decls, shorthand) -> pick_side(decls[shorthand], shorthand, side, origin)
        true -> nil
      end
    end)
  end

  defp pick_side(value, shorthand, side, origin) do
    index = Enum.find_index(sides_of(shorthand), &(&1 == side))

    picked =
      case split_slash(value) do
        # `border-radius: 8px 16px / 4px`: each half has its own 1-4 values.
        [h, v] when shorthand == "border-radius" ->
          nth_side(split_top_level(h), index, h) <> " " <> nth_side(split_top_level(v), index, v)

        _ ->
          nth_side(split_top_level(value), index, value)
      end

    {picked, origin}
  end

  # Splits on a "/" outside parentheses (not the one in `calc(1px / 2)`).
  defp split_slash(value) do
    {parts, cur, _} =
      value
      |> String.graphemes()
      |> Enum.reduce({[], "", 0}, fn
        "(", {p, c, d} -> {p, c <> "(", d + 1}
        ")", {p, c, d} -> {p, c <> ")", max(d - 1, 0)}
        "/", {p, c, 0} -> {[String.trim(c) | p], "", 0}
        ch, {p, c, d} -> {p, c <> ch, d}
      end)

    Enum.reverse([String.trim(cur) | parts])
  end

  # A border side as the browser computes it: Desktop's declarations, then
  # each narrower breakpoint's, each in the order the stylesheet writes them
  # (`border`, `border-width`/`-style`/`-color`, then `border-top` …).
  defp border_side(styles, bp, side) do
    case border_cascade(styles, bp, side) do
      {state, origin} when origin != nil and state != :unknown -> {border_text(state), origin}
      _ -> nil
    end
  end

  # What the browser shows on one side at `bp`: its text, `nil` when no
  # border property reaches it, `:unknown` for a variable or CSS-wide keyword.
  defp border_shown(styles, bp, side) do
    case border_cascade(styles, bp, side) do
      {_state, nil} -> nil
      {:unknown, _origin} -> :unknown
      {state, _origin} -> border_text(state)
    end
  end

  defp border_cascade(styles, bp, side) do
    chain = Enum.reverse([bp | Breakpoints.ancestors(bp)])
    index = Enum.find_index(@edges, &(&1 == side))

    Enum.reduce(chain, {%{}, nil}, fn at, {state, origin} ->
      decls = Map.get(styles, at, %{})

      case border_steps(decls, side, index) do
        [] ->
          {state, origin}

        steps ->
          {Enum.reduce(steps, state, & &1.(&2)), if(at == bp, do: :own, else: {:inherited, at})}
      end
    end)
  end

  # The declarations at one breakpoint that touch this side, in the order
  # the stylesheet writes them, as functions of the side's state.
  defp border_steps(decls, side, index) do
    [
      {"border", :all},
      {"border-width", :w},
      {"border-style", :s},
      {"border-color", :c},
      {"border-" <> side, :all}
    ]
    # A declaration the browser drops does not count, not even as origin.
    |> Enum.filter(fn {prop, key} ->
      Map.has_key?(decls, prop) and not dropped?(key, decls[prop])
    end)
    |> Enum.map(fn {prop, key} -> &border_step(&1, key, decls[prop], index) end)
  end

  @bare_number ~r/\A[+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?\z/i
  @length ~r/\A([+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?[a-z%]+|thin|medium|thick)\z/

  @border_styles ~w(none hidden dotted dashed solid double groove ridge inset outset)

  # One declaration applied to a side's state: a whole shorthand replaces
  # it; a part (`border-width: 1px 2px`) sets this side's piece.
  defp border_step(state, key, value, index) do
    cond do
      key == :all -> parse_border(value)
      state == :unknown -> :unknown
      opaque?(value) -> :unknown
      true -> Map.put(state, key, side_part(key, value, index))
    end
  end

  # The browser drops a declaration with a unitless non-zero width
  # (`border-width: 8`). A variable decides only when used, so not here.
  defp dropped?(key, value) when key in [:all, :w] do
    not opaque?(value) and
      value |> split_top_level() |> Enum.any?(&(bare_number?(&1) and not zero?(&1)))
  end

  defp dropped?(_key, _value), do: false

  defp part_key("border"), do: :all
  defp part_key("border-width"), do: :w
  defp part_key("border-" <> _side), do: :all
  defp part_key(_prop), do: :other

  defp bare_number?(token), do: Regex.match?(@bare_number, token)

  # `0`, `0.0`, `-0`, `.0`, `0e5`: a zero needs no unit.
  defp zero?(token), do: Regex.match?(~r/\A[+-]?(0+\.?0*|\.0+)(e[+-]?\d+)?\z/i, token)

  defp side_part(:s, v, index), do: String.downcase(nth_side(split_top_level(v), index, v))
  defp side_part(_key, v, index), do: nth_side(split_top_level(v), index, v)

  @wide_keywords ~w(inherit initial unset revert revert-layer)
  @width_functions ~w(calc( min( max( clamp()

  defp opaque?(value) do
    lower = String.downcase(value)
    String.contains?(lower, "var(") or Enum.any?(split_top_level(lower), &(&1 in @wide_keywords))
  end

  defp parse_border(value) do
    if opaque?(value) do
      :unknown
    else
      value
      |> split_top_level()
      |> Enum.reduce(%{w: "medium", s: "none", c: nil}, &border_token/2)
    end
  end

  # CSS keywords are case-insensitive; widths may be computed.
  defp border_token(token, acc) do
    lower = String.downcase(token)

    cond do
      lower in @border_styles -> %{acc | s: lower}
      Regex.match?(@length, lower) or (bare_number?(lower) and zero?(lower)) -> %{acc | w: token}
      String.starts_with?(lower, @width_functions) -> %{acc | w: token}
      true -> %{acc | c: token}
    end
  end

  defp border_text(state) when not is_map_key(state, :s), do: "none"
  defp border_text(%{s: s}) when s in [nil, "none", "hidden"], do: "none"

  defp border_text(state) do
    [state[:w] || "medium", state[:s], state[:c]] |> Enum.filter(& &1) |> Enum.join(" ")
  end

  # CSS's one-to-four-value rule: top, right, bottom, left (or the corners
  # clockwise from top-left), the missing ones copied from their opposite.
  defp nth_side([a], _i, _value), do: a
  defp nth_side([a, b], i, _value), do: Enum.at([a, b, a, b], i)
  defp nth_side([a, b, c], i, _value), do: Enum.at([a, b, c, b], i)
  defp nth_side([_, _, _, _] = four, i, _value), do: Enum.at(four, i)
  defp nth_side(_parts, _i, value), do: value

  # Splits on spaces outside parentheses (`calc(1px + 2px) 4px` is two parts).
  defp split_top_level(value) do
    {parts, current, _depth} =
      value
      |> String.trim()
      |> String.graphemes()
      |> Enum.reduce({[], "", 0}, fn
        "(", {parts, cur, d} -> {parts, cur <> "(", d + 1}
        ")", {parts, cur, d} -> {parts, cur <> ")", max(d - 1, 0)}
        c, {parts, cur, 0} when c in [" ", "\t", "\n"] -> {push(parts, cur), "", 0}
        c, {parts, cur, d} -> {parts, cur <> c, d}
      end)

    Enum.reverse(push(parts, current))
  end

  defp push(parts, ""), do: parts
  defp push(parts, value), do: [value | parts]

  defp current_value({value, _origin}), do: value
  defp current_value(nil), do: nil

  defp value_hint(nil), do: nil
  defp value_hint({value, :own}), do: value

  defp value_hint({value, {:inherited, from}}),
    do: "#{value} · #{Breakpoints.get(from).label}"

  defp reset_hint(styles, bp, shorthand, side) do
    longhand = longhand(shorthand, side)

    without =
      case styles do
        %{^bp => decls} -> Map.put(styles, bp, Map.delete(decls, longhand))
        _ -> styles
      end

    cond do
      shorthand == "border" and border_shown(without, bp, side) == :unknown ->
        gettext("back to a variable")

      result = side_value(without, bp, shorthand, side) ->
        gettext("back to %{value}", value: elem(result, 0))

      true ->
        gettext("back to unset")
    end
  end

  defp effective(styles, bp, prop), do: Map.get(Style.effective(styles, bp), prop)

  # ── palette and properties ──────────────────────────────────────────

  defp palette_items(state, node, type) do
    parent = Tree.parent(state.tree, node["id"])

    [
      Components.accepts?(node["type"], type) &&
        item(gettext("Inside %{name}, at the end", name: name(node)), "palette_insert", %{
          "type" => type,
          "position" => "inside"
        }),
      parent && Components.accepts?(parent["type"], type) &&
        item(gettext("Before %{name}", name: name(node)), "palette_insert", %{
          "type" => type,
          "position" => "before"
        }),
      parent && Components.accepts?(parent["type"], type) &&
        item(gettext("After %{name}", name: name(node)), "palette_insert", %{
          "type" => type,
          "position" => "after"
        })
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> [item(gettext("Cannot go here"), "noop", %{}, disabled: true)]
      items -> items
    end
  end

  defp prop_items(state, node, prop) do
    styles = node["styles"] || %{}
    bp = state.breakpoint
    source = Style.source(styles, bp, prop)
    clip = Map.get(state, :value_clipboard)
    bp_label = Breakpoints.get(bp).label

    value =
      case source do
        {:own, v} -> v
        {:inherited, _, v} -> v
        :unset -> nil
      end

    [
      item(
        gettext("Reset on %{bp}", bp: bp_label),
        "style",
        %{"set" => Map.new([prop | StyleSchema.covers(prop)], &{&1, ""})},
        disabled: not own_any?(styles, bp, prop),
        hint: inherited_value_hint(source, styles, bp, prop)
      ),
      item(gettext("Use on all screens"), "promote", %{"prop" => prop},
        disabled: promote_noop?(state.tree, state.selected, bp, prop),
        hint: value
      ),
      sep(),
      item(gettext("Copy value"), "copy_value", %{"prop" => prop},
        disabled: value == nil,
        hint: value
      ),
      item(gettext("Paste value"), "paste_value", %{"prop" => prop},
        disabled: clip == nil,
        hint: clip && clip.value
      )
    ]
    |> Enum.filter(& &1)
  end

  defp own_any?(styles, bp, prop) do
    decls = Map.get(styles, bp, %{})
    Enum.any?([prop | StyleSchema.covers(prop)], &Map.has_key?(decls, &1))
  end

  # "All screens" would change nothing.
  defp promote_noop?(tree, id, bp, prop) do
    case do_run(tree, id, bp, "promote", %{"prop" => prop}) do
      {:ok, ^tree, _} -> true
      {:ok, _tree, _} -> false
      _error -> true
    end
  end

  # What the reset leaves: the same breakpoint's other declarations stay.
  defp inherited_value_hint({:own, _}, styles, bp, prop) do
    cleared = Map.update(styles, bp, %{}, &Map.drop(&1, [prop | StyleSchema.covers(prop)]))

    case {Style.source(cleared, bp, prop), border_edge(prop)} do
      {{:inherited, from, v}, _} ->
        "#{v} · #{Breakpoints.get(from).label}"

      {_, edge} when edge != nil ->
        border_hint(border_shown(cleared, bp, edge), cleared, bp, edge)

      _ ->
        shorthand_hint(cleared, bp, prop)
    end
  end

  defp inherited_value_hint(_source, _styles, _bp, _prop), do: nil

  defp border_edge("border-" <> edge) when edge in @edges, do: edge
  defp border_edge(_prop), do: nil

  # A variable decides the side: name the declaration that holds it.
  defp border_hint(:unknown, styles, bp, edge), do: shorthand_hint(styles, bp, "border-" <> edge)
  defp border_hint(nil, _styles, _bp, _edge), do: gettext("unset")

  defp border_hint(_text, styles, bp, edge) do
    case border_side(styles, bp, edge) do
      {text, :own} -> text
      {text, {:inherited, at}} -> "#{text} · #{Breakpoints.get(at).label}"
    end
  end

  # Left to a shorthand (here or wider): name it.
  defp shorthand_hint(styles, bp, prop) do
    shorthands = StyleSchema.covering(prop)

    Enum.find_value([bp | Breakpoints.ancestors(bp)], gettext("unset"), fn at ->
      decls = Map.get(styles, at, %{})

      if short =
           Enum.find(
             shorthands,
             &(Map.has_key?(decls, &1) and not dropped?(part_key(&1), decls[&1]))
           ),
         do: gettext("from %{prop}", prop: short) <> " · " <> Breakpoints.get(at).label
    end)
  end

  # ── helpers ─────────────────────────────────────────────────────────

  @doc "A short name for a node: its label and tag or level, or its text."
  @spec name(map()) :: String.t()
  def name(%{"type" => "root"}), do: gettext("Page")

  def name(node) do
    case Components.get(node["type"]) do
      nil ->
        node["type"]

      mod ->
        detail = node["props"]["tag"] || node["props"]["level"]
        if detail && detail != "div", do: "#{mod.label()} · #{detail}", else: mod.label()
    end
  end

  @doc false
  def item(label, action, args, opts \\ []) do
    %{"label" => label, "action" => action, "args" => args}
    |> put_opt("hint", opts[:hint])
    |> put_opt("kbd", opts[:kbd])
    |> put_opt("checked", opts[:checked] == true || nil)
    |> put_opt("disabled", opts[:disabled] == true || nil)
    |> put_opt("danger", opts[:danger] == true || nil)
  end

  @doc false
  def submenu(label, items, opts \\ []) do
    %{"label" => label, "items" => items}
    |> put_opt("hint", opts[:hint])
    |> put_opt("kbd", opts[:kbd])
    |> put_opt("preview", opts[:preview])
    |> put_opt("disabled", (opts[:disabled] == true or items == []) || nil)
  end

  @doc false
  def sep, do: %{"sep" => true}

  @doc false
  def heading(label), do: %{"heading" => label}

  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, _key, false), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)

  # ── running ─────────────────────────────────────────────────────────

  @doc """
  Applies a document-changing menu action to node `id` at breakpoint `bp`.

  Returns `{:ok, tree, select_id}` (the id to select afterwards) or
  `{:error, message}`. Actions that need the editor (the clipboard, the
  inspector, undo) return `:editor` for the caller to handle.
  """
  @spec run(map(), String.t(), String.t(), String.t(), map()) ::
          {:ok, map(), String.t()} | {:error, String.t()} | :editor
  def run(tree, id, bp, action, args) do
    cond do
      Tree.find(tree, id) == nil -> {:error, gettext("That element is gone.")}
      not Breakpoints.valid?(bp) -> {:error, gettext("Unknown screen size.")}
      true -> do_run(tree, id, bp, action, args || %{})
    end
  end

  defp do_run(tree, id, _bp, "insert", %{"type" => type, "position" => pos}) do
    with {:ok, position} <- position(pos) do
      Tree.insert(tree, type, id, position)
    end
  end

  defp do_run(tree, id, _bp, "add_section", _args) do
    with {:ok, tree, new_id} <- Tree.insert(tree, "div", id, :inside),
         {:ok, tree} <- Tree.put_props(tree, new_id, %{"tag" => "section"}) do
      {:ok, tree, new_id}
    end
  end

  defp do_run(tree, id, _bp, "duplicate", _args) do
    if root?(tree, id),
      do: {:error, gettext("The page itself cannot be duplicated.")},
      else: Tree.duplicate(tree, id)
  end

  defp do_run(tree, id, _bp, "delete", _args) do
    parent = Tree.parent(tree, id)

    with {:ok, tree} <- Tree.delete(tree, id), do: {:ok, tree, parent["id"]}
  end

  defp do_run(tree, id, _bp, "wrap", _args), do: Tree.wrap(tree, id)

  defp do_run(tree, id, _bp, "unwrap", _args) do
    parent = Tree.parent(tree, id)

    with {:ok, tree, first} <- Tree.unwrap(tree, id),
         do: {:ok, tree, first || (parent && parent["id"])}
  end

  defp do_run(tree, id, _bp, "move", %{"dir" => dir}) when dir in ["up", "down"] do
    with {:ok, tree} <- Tree.move_step(tree, id, String.to_existing_atom(dir)),
         do: {:ok, tree, id}
  end

  defp do_run(tree, id, _bp, "convert", %{"type" => type}) when is_binary(type) do
    with {:ok, tree} <- Tree.convert(tree, id, type), do: {:ok, tree, id}
  end

  defp do_run(tree, id, _bp, "prop", %{"key" => key, "value" => value})
       when is_binary(key) and is_binary(value) do
    with {:ok, tree} <- Tree.put_props(tree, id, %{key => value}), do: {:ok, tree, id}
  end

  # Several properties at once, one undo step: all or nothing.
  defp do_run(tree, id, bp, "style", %{"set" => set}) when is_map(set) and map_size(set) <= 16 do
    set
    |> Enum.sort_by(fn {_prop, value} -> value != "" end)
    |> Enum.reduce_while({:ok, tree}, fn {prop, value}, {:ok, tree} ->
      case Tree.put_style(tree, id, bp, to_string(prop), value) do
        {:ok, tree} -> {:cont, {:ok, tree}}
        {:error, reason} -> {:halt, {:error, "#{prop}: #{reason}"}}
      end
    end)
    |> case do
      {:ok, tree} -> {:ok, tree, id}
      error -> error
    end
  end

  # "Use on all screens": the value seen at this breakpoint becomes the
  # Desktop value and everything that overrides it goes (narrower
  # breakpoints' values, and for padding and the like every single side),
  # in one step.
  # "Use on all screens": the property, with every longhand it covers,
  # becomes on Desktop exactly what this screen size shows, and the narrower
  # sizes stop overriding it. Where a narrower size keeps a shorthand that
  # would reset a promoted longhand, the longhand is written there too.
  # The border properties overlap in part, so copying declarations could
  # reorder them: each side is written as the browser shows it here.
  defp do_run(tree, id, bp, "promote", %{"prop" => prop}) when is_binary(prop) do
    if prop in StyleSchema.border_family(),
      do: promote_border(tree, id, bp),
      else: promote_group(tree, id, bp, prop)
  end

  defp do_run(tree, id, _bp, "hide", %{"bp" => at, "hidden" => hidden?})
       when is_binary(at) and is_boolean(hidden?) do
    with {:ok, tree} <- Tree.put_hidden(tree, id, at, hidden?), do: {:ok, tree, id}
  end

  defp do_run(_tree, _id, _bp, action, _args)
       when action in ~w(copy cut paste edit_text retarget copy_styles paste_styles clear_styles
                         copy_value paste_value inspect page_settings undo redo palette_insert noop),
       do: :editor

  defp do_run(_tree, _id, _bp, _action, _args), do: {:error, gettext("Unknown action.")}

  defp promote_border(tree, id, bp) do
    styles = (Tree.find(tree, id) || %{})["styles"] || %{}
    shown = Enum.map(@edges, &border_shown(styles, bp, &1))

    if :unknown in shown or Enum.all?(shown, &is_nil/1),
      do: {:error, gettext("Nothing to use.")},
      else: apply_writes(tree, id, border_writes(shown))
  end

  # Desktop gets the sides a border property reaches (one `border` when
  # all four match); a side none reaches keeps the component's own look.
  # Every other border declaration goes.
  defp border_writes(texts) do
    [base | _] = keys = Breakpoints.keys()

    sets =
      case Enum.uniq(texts) do
        [one] when one != nil ->
          [{base, "border", one}]

        _ ->
          for {side, text} <- Enum.zip(@edges, texts),
              text != nil,
              do: {base, "border-" <> side, text}
      end

    for(at <- keys, k <- StyleSchema.border_family(), do: {at, k, nil}) ++ sets
  end

  defp promote_group(tree, id, bp, prop) do
    with %{} = node <- Tree.find(tree, id),
         true <- StyleSchema.allowed_property?(prop) do
      styles = node["styles"] || %{}
      group = [prop | StyleSchema.covers(prop)]
      shown = Map.take(Style.effective(styles, bp), group)

      if shown == %{},
        do: {:error, gettext("Nothing to use.")},
        else: apply_writes(tree, id, promote_writes(styles, group, shown))
    else
      _ -> {:error, gettext("Nothing to use.")}
    end
  end

  # A shorthand at `at`, outside the group, that resets a member of it.
  defp kept_shorthand?(styles, at, group) do
    decls = Map.get(styles, at, %{})

    Enum.any?(group, fn k ->
      Enum.any?(StyleSchema.covering(k), &(&1 not in group and Map.has_key?(decls, &1)))
    end)
  end

  defp promote_writes(styles, group, shown) do
    [base | narrower] = Breakpoints.keys()

    keeps =
      for at <- narrower,
          kept_shorthand?(styles, at, group),
          k <- Map.keys(shown),
          do: {at, k, shown[k]}

    for(k <- group, do: {base, k, shown[k]}) ++
      for(at <- narrower, k <- group, do: {at, k, nil}) ++ keeps
  end

  defp apply_writes(tree, id, writes) do
    writes
    |> Enum.reduce_while({:ok, tree}, fn {at, k, v}, {:ok, tree} ->
      case Tree.put_style(tree, id, at, k, v) do
        {:ok, tree} -> {:cont, {:ok, tree}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, tree} -> {:ok, tree, id}
      error -> error
    end
  end

  defp root?(tree, id), do: tree["root"]["id"] == id

  @doc false
  def position("before"), do: {:ok, :before}
  def position("after"), do: {:ok, :after}
  def position("inside"), do: {:ok, :inside}
  def position(_), do: {:error, gettext("Unknown position.")}
end
