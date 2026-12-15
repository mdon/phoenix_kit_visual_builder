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

  # Elementor's "Hide on Mobile": display none at this breakpoint only.
  defp hide_item(state, node) do
    bp = state.breakpoint
    label = Breakpoints.get(bp).label

    case get_in(node, ["styles", bp, "display"]) do
      "none" ->
        item(gettext("Show on %{bp}", bp: label), "style", %{"set" => %{"display" => ""}})

      _ ->
        item(
          if(bp == Breakpoints.base(),
            do: gettext("Hide on all screens"),
            else: gettext("Hide on %{bp}", bp: label)
          ),
          "style",
          %{"set" => %{"display" => "none"}}
        )
    end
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
    container? = Components.container?(node["type"])

    can_unwrap =
      container? and parent != nil and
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
      item(gettext("Clip content to the corners"), "style", %{"set" => %{"overflow" => "hidden"}},
        checked: effective(styles, bp, "overflow") == "hidden"
      )
    ]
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
        hint: inherited_hint(styles, bp, shorthand, side)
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
    |> Map.put(shorthand, value || "")
  end

  @doc """
  The value of one side of a four-sided property at `bp`, after
  inheritance, and where it comes from: `{value, :own | {:inherited, bp}}`,
  or `nil` when nothing sets it. A side set by a shorthand is read out of
  the shorthand (`padding: 8px 16px` gives `16px` on the right).
  """
  @spec side_value(map(), String.t(), String.t(), String.t()) ::
          {String.t(), :own | {:inherited, String.t()}} | nil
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

  defp pick_side(value, "border", _side, origin), do: {value, origin}

  defp pick_side(value, shorthand, side, origin) do
    # `border-radius: 8px / 4px` (elliptical): show it whole.
    if String.contains?(value, "/") do
      {value, origin}
    else
      index = Enum.find_index(sides_of(shorthand), &(&1 == side))
      {nth_side(split_top_level(value), index, value), origin}
    end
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

  defp inherited_hint(styles, bp, shorthand, side) do
    case Breakpoints.ancestors(bp) do
      [] ->
        nil

      [parent_bp | _] ->
        case side_value(styles, parent_bp, shorthand, side) do
          nil -> nil
          {value, _} -> gettext("back to %{value}", value: value)
        end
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
      item(gettext("Reset on %{bp}", bp: bp_label), "style", %{"set" => %{prop => ""}},
        disabled: not match?({:own, _}, source),
        hint: inherited_value_hint(source, styles, bp, prop)
      ),
      item(gettext("Use on all screens"), "promote", %{"prop" => prop},
        disabled: value == nil or not overridden?(styles, bp, prop),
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

  # Whether any breakpoint other than Desktop sets the property, or this
  # breakpoint is not Desktop: otherwise "all screens" changes nothing.
  defp overridden?(styles, bp, prop) do
    bp != Breakpoints.base() or
      Enum.any?(tl(Breakpoints.keys()), &Map.has_key?(Map.get(styles, &1, %{}), prop))
  end

  defp inherited_value_hint({:own, _}, styles, bp, prop) do
    case Style.source(Map.delete(styles, bp), bp, prop) do
      {:inherited, from, v} -> "#{v} · #{Breakpoints.get(from).label}"
      _ -> gettext("unset")
    end
  end

  defp inherited_value_hint(_source, _styles, _bp, _prop), do: nil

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
  # Desktop value and every narrower override of it goes, in one step.
  defp do_run(tree, id, bp, "promote", %{"prop" => prop}) when is_binary(prop) do
    node = Tree.find(tree, id)

    case Map.get(Style.effective(node["styles"] || %{}, bp), prop) do
      nil ->
        {:error, gettext("Nothing to use.")}

      value ->
        Breakpoints.keys()
        |> tl()
        |> Enum.reduce_while(Tree.put_style(tree, id, Breakpoints.base(), prop, value), fn
          at, {:ok, tree} -> {:cont, Tree.put_style(tree, id, at, prop, nil)}
          _at, error -> {:halt, error}
        end)
        |> case do
          {:ok, tree} -> {:ok, tree, id}
          error -> error
        end
    end
  end

  defp do_run(_tree, _id, _bp, action, _args)
       when action in ~w(copy cut paste edit_text retarget copy_styles paste_styles clear_styles
                         copy_value paste_value inspect page_settings undo redo palette_insert noop),
       do: :editor

  defp do_run(_tree, _id, _bp, _action, _args), do: {:error, gettext("Unknown action.")}

  defp root?(tree, id), do: tree["root"]["id"] == id

  @doc false
  def position("before"), do: {:ok, :before}
  def position("after"), do: {:ok, :after}
  def position("inside"), do: {:ok, :inside}
  def position(_), do: {:error, gettext("Unknown position.")}
end
