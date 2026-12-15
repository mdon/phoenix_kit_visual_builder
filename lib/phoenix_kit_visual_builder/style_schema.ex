defmodule PhoenixKitVisualBuilder.StyleSchema do
  @moduledoc """
  The style controls the inspector shows, as data.

  Every control edits one CSS property. A group may carry a `:when`
  condition, read against the node's effective styles at the breakpoint
  being edited (or its parent's, for the child-placement group), so the
  Flexbox controls appear only on a flex container and the Grid ones only on
  a grid.

  Control kinds:

    * `:select` - a fixed list of keywords (`:options`)
    * `:choice` - the same, rendered as a row of buttons
    * `:text` - a free value, checked by `PhoenixKitVisualBuilder.Style`;
      `:presets` become a datalist of suggestions
    * `:color` - a colour picker plus a free value
    * `:box` - four longhands edited together (`:sides` lists them)

  This list is also the property allowlist: `PhoenixKitVisualBuilder.Style`
  accepts exactly the properties named here.
  """

  @lengths ~w(auto 0 4px 8px 12px 16px 24px 32px 48px 64px 100% 50% 1rem 2rem 100vh fit-content max-content min-content)

  @flex_justify ~w(flex-start center flex-end space-between space-around space-evenly stretch start end)
  @align ~w(stretch flex-start center flex-end baseline start end)
  @align_content ~w(normal stretch flex-start center flex-end space-between space-around space-evenly start end)
  @grid_items ~w(stretch start center end baseline)

  @groups [
    %{
      key: "layout",
      label: "Layout",
      controls: [
        %{
          prop: "display",
          kind: :choice,
          options: ~w(block flex grid inline-block inline inline-flex inline-grid contents none)
        }
      ]
    },
    %{
      key: "flex",
      label: "Flexbox",
      when: {:self, "display", ~w(flex inline-flex)},
      controls: [
        %{
          prop: "flex-direction",
          kind: :choice,
          options: ~w(row column row-reverse column-reverse)
        },
        %{prop: "flex-wrap", kind: :choice, options: ~w(nowrap wrap wrap-reverse)},
        %{prop: "justify-content", kind: :select, options: @flex_justify},
        %{prop: "align-items", kind: :select, options: @align},
        %{prop: "align-content", kind: :select, options: @align_content},
        %{prop: "gap", kind: :text, presets: ~w(0 4px 8px 16px 24px 32px 1rem 2rem)},
        %{prop: "row-gap", kind: :text, presets: ~w(0 8px 16px 1rem)},
        %{prop: "column-gap", kind: :text, presets: ~w(0 8px 16px 1rem)}
      ]
    },
    %{
      key: "grid",
      label: "Grid",
      when: {:self, "display", ~w(grid inline-grid)},
      controls: [
        %{
          prop: "grid-template-columns",
          kind: :text,
          presets: [
            "1fr 1fr",
            "1fr 1fr 1fr",
            "repeat(4, 1fr)",
            "2fr 1fr",
            "1fr 2fr",
            "repeat(auto-fit, minmax(240px, 1fr))",
            "repeat(auto-fill, minmax(160px, 1fr))"
          ]
        },
        %{
          prop: "grid-template-rows",
          kind: :text,
          presets: ["auto", "auto 1fr auto", "repeat(2, 1fr)"]
        },
        %{prop: "grid-template-areas", kind: :textarea, presets: []},
        %{
          prop: "grid-auto-flow",
          kind: :choice,
          options: ["row", "column", "dense", "row dense", "column dense"]
        },
        %{prop: "grid-auto-columns", kind: :text, presets: ~w(auto 1fr min-content max-content)},
        %{prop: "grid-auto-rows", kind: :text, presets: ~w(auto 1fr min-content max-content)},
        %{prop: "gap", kind: :text, presets: ~w(0 4px 8px 16px 24px 32px 1rem 2rem)},
        %{prop: "row-gap", kind: :text, presets: ~w(0 8px 16px 1rem)},
        %{prop: "column-gap", kind: :text, presets: ~w(0 8px 16px 1rem)},
        %{prop: "justify-items", kind: :select, options: @grid_items},
        %{prop: "align-items", kind: :select, options: @grid_items},
        %{prop: "justify-content", kind: :select, options: @align_content},
        %{prop: "align-content", kind: :select, options: @align_content}
      ]
    },
    %{
      key: "flex_child",
      label: "Flex item",
      when: {:parent, "display", ~w(flex inline-flex)},
      controls: [
        %{prop: "flex-grow", kind: :text, presets: ~w(0 1 2)},
        %{prop: "flex-shrink", kind: :text, presets: ~w(0 1)},
        %{prop: "flex-basis", kind: :text, presets: ~w(auto 0 25% 33.333% 50% 100% 200px)},
        %{prop: "align-self", kind: :select, options: ["auto" | @align]},
        %{prop: "order", kind: :text, presets: ~w(-1 0 1 2 3)}
      ]
    },
    %{
      key: "grid_child",
      label: "Grid item",
      when: {:parent, "display", ~w(grid inline-grid)},
      controls: [
        %{
          prop: "grid-column",
          kind: :text,
          presets: ["span 2", "span 3", "1 / -1", "1 / 3", "2 / 4"]
        },
        %{prop: "grid-row", kind: :text, presets: ["span 2", "1 / -1", "1 / 3"]},
        %{prop: "grid-area", kind: :text, presets: []},
        %{prop: "justify-self", kind: :select, options: ["auto" | @grid_items]},
        %{prop: "align-self", kind: :select, options: ["auto" | @grid_items]},
        %{prop: "order", kind: :text, presets: ~w(-1 0 1 2 3)}
      ]
    },
    %{
      key: "size",
      label: "Size",
      controls: [
        %{prop: "width", kind: :text, presets: @lengths},
        %{prop: "height", kind: :text, presets: @lengths},
        %{prop: "min-width", kind: :text, presets: @lengths},
        %{
          prop: "max-width",
          kind: :text,
          presets: ~w(none 480px 640px 768px 1024px 1200px 1280px 100%)
        },
        %{prop: "min-height", kind: :text, presets: @lengths},
        %{prop: "max-height", kind: :text, presets: ~w(none 100% 100vh)},
        %{prop: "aspect-ratio", kind: :text, presets: ["auto", "1", "16 / 9", "4 / 3", "3 / 2"]},
        %{prop: "overflow", kind: :select, options: ~w(visible hidden auto scroll clip)},
        %{prop: "box-sizing", kind: :select, options: ~w(border-box content-box)}
      ]
    },
    %{
      key: "spacing",
      label: "Spacing",
      controls: [
        %{
          prop: "margin",
          kind: :box,
          sides: ~w(margin-top margin-right margin-bottom margin-left),
          presets: ~w(0 auto 4px 8px 16px 24px 32px 48px 1rem 2rem)
        },
        %{
          prop: "padding",
          kind: :box,
          sides: ~w(padding-top padding-right padding-bottom padding-left),
          presets: ~w(0 4px 8px 16px 24px 32px 48px 1rem 2rem)
        }
      ]
    },
    %{
      key: "position",
      label: "Position",
      controls: [
        %{prop: "position", kind: :select, options: ~w(static relative absolute fixed sticky)},
        %{prop: "top", kind: :text, presets: ~w(auto 0 50% 100%)},
        %{prop: "right", kind: :text, presets: ~w(auto 0 50% 100%)},
        %{prop: "bottom", kind: :text, presets: ~w(auto 0 50% 100%)},
        %{prop: "left", kind: :text, presets: ~w(auto 0 50% 100%)},
        %{prop: "z-index", kind: :text, presets: ~w(auto 0 1 10 50 100)}
      ]
    },
    %{
      key: "typography",
      label: "Typography",
      controls: [
        %{
          prop: "font-family",
          kind: :text,
          presets: [
            "inherit",
            "system-ui, sans-serif",
            "Georgia, serif",
            "ui-monospace, monospace"
          ]
        },
        %{
          prop: "font-size",
          kind: :text,
          presets: ~w(12px 14px 16px 18px 20px 24px 32px 48px 64px 1rem 1.25rem 2rem 3rem)
        },
        %{
          prop: "font-weight",
          kind: :select,
          options: ~w(100 200 300 400 500 600 700 800 900 normal bold)
        },
        %{prop: "line-height", kind: :text, presets: ~w(1 1.2 1.5 1.75 2 normal)},
        %{prop: "letter-spacing", kind: :text, presets: ~w(normal -0.02em 0.02em 0.05em 0.1em)},
        %{prop: "text-align", kind: :choice, options: ~w(left center right justify)},
        %{prop: "color", kind: :color},
        %{
          prop: "text-transform",
          kind: :select,
          options: ~w(none uppercase lowercase capitalize)
        },
        %{
          prop: "text-decoration",
          kind: :select,
          options: ~w(none underline line-through overline)
        },
        %{prop: "font-style", kind: :select, options: ~w(normal italic)},
        %{prop: "white-space", kind: :select, options: ~w(normal nowrap pre-wrap pre-line)},
        %{prop: "overflow-wrap", kind: :select, options: ~w(normal break-word anywhere)}
      ]
    },
    %{
      key: "background",
      label: "Background",
      controls: [
        %{prop: "background-color", kind: :color},
        %{
          prop: "background-image",
          kind: :text,
          presets: [
            "none",
            "linear-gradient(135deg, #6366f1, #ec4899)",
            "linear-gradient(to bottom, #f8fafc, #e2e8f0)",
            "radial-gradient(circle at top, #fde68a, transparent 60%)"
          ]
        }
      ]
    },
    %{
      key: "border",
      label: "Border",
      controls: [
        %{
          prop: "border",
          kind: :box,
          sides: ~w(border-top border-right border-bottom border-left),
          presets: ["none", "1px solid", "2px solid", "1px dashed", "1px solid currentColor"]
        },
        %{prop: "border-width", kind: :text, presets: ~w(0 1px 2px 4px)},
        %{prop: "border-style", kind: :select, options: ~w(none solid dashed dotted double)},
        %{prop: "border-color", kind: :color},
        %{
          prop: "border-radius",
          kind: :box,
          corners: true,
          sides:
            ~w(border-top-left-radius border-top-right-radius border-bottom-right-radius border-bottom-left-radius),
          presets: ~w(0 4px 8px 12px 16px 24px 9999px 50%)
        },
        %{
          prop: "box-shadow",
          kind: :text,
          presets: [
            "none",
            "0 1px 2px rgb(0 0 0 / 0.05)",
            "0 4px 12px rgb(0 0 0 / 0.1)",
            "0 20px 40px rgb(0 0 0 / 0.15)"
          ]
        }
      ]
    },
    %{
      key: "effects",
      label: "Effects",
      controls: [
        %{prop: "opacity", kind: :text, presets: ~w(0 0.25 0.5 0.75 1)},
        %{
          prop: "transform",
          kind: :text,
          presets: ["none", "translateY(-4px)", "scale(1.05)", "rotate(-2deg)"]
        },
        %{prop: "cursor", kind: :select, options: ~w(auto default pointer text move not-allowed)}
      ]
    }
  ]

  # Properties the inspector has no control for yet but a document may
  # carry: shorthands a hand-written or imported document uses.
  @extra_properties ~w(
    flex flex-flow place-items place-content place-self grid-template grid
    inset background
    font text-shadow transition outline outline-offset object-fit object-position
    visibility list-style text-overflow vertical-align
  )

  @properties (Enum.flat_map(@groups, fn group ->
                 Enum.flat_map(group.controls, fn control ->
                   [control.prop | Map.get(control, :sides, [])]
                 end)
               end) ++ @extra_properties)
              |> Enum.uniq()

  @keywords Enum.reduce(@groups, %{}, fn group, acc ->
              Enum.reduce(group.controls, acc, fn
                %{kind: kind, prop: prop, options: options}, acc
                when kind in [:select, :choice] ->
                  Map.update(acc, prop, options, &Enum.uniq(&1 ++ options))

                _control, acc ->
                  acc
              end)
            end)

  @doc "The inspector's control groups, in display order."
  @spec groups() :: [map()]
  def groups, do: @groups

  @doc "Every CSS property a document may carry."
  @spec properties() :: [String.t()]
  def properties, do: @properties

  @doc """
  The keywords `prop` is limited to when the inspector edits it with a
  fixed list, or `nil` for a free value.
  """
  @spec keywords(String.t()) :: [String.t()] | nil
  def keywords(prop), do: Map.get(@keywords, prop)

  @sides Enum.reduce(@groups, %{}, fn group, acc ->
           Enum.reduce(group.controls, acc, fn
             %{prop: prop, sides: sides}, acc -> Map.put(acc, prop, sides)
             _control, acc -> acc
           end)
         end)

  @doc "The longhands a four-sided control edits with `prop` (`padding-top` …), or `[]`."
  @spec sides(String.t()) :: [String.t()]
  def sides(prop), do: Map.get(@sides, prop, [])

  @border_sides ~w(border-top border-right border-bottom border-left)
  @border_parts ~w(border-width border-style border-color)

  # Shorthands and every allowed property they reset entirely.
  @covers @sides
          |> Map.update("border", [], &(@border_parts ++ &1))
          |> Map.merge(%{
            "gap" => ~w(row-gap column-gap),
            "flex" => ~w(flex-grow flex-shrink flex-basis),
            "flex-flow" => ~w(flex-direction flex-wrap),
            "inset" => ~w(top right bottom left),
            "background" => ~w(background-color background-image),
            "font" => ~w(font-family font-size font-style font-weight line-height),
            "grid-template" => ~w(grid-template-columns grid-template-rows grid-template-areas),
            "grid" =>
              ~w(grid-template grid-template-columns grid-template-rows grid-template-areas
                 grid-auto-columns grid-auto-rows grid-auto-flow),
            "grid-area" => ~w(grid-row grid-column),
            "place-items" => ~w(align-items justify-items),
            "place-content" => ~w(align-content justify-content),
            "place-self" => ~w(align-self justify-self)
          })

  # Also partly reset: `border-width` changes every side's width, so a wider
  # `border-top` no longer shows as one value.
  @masks Enum.reduce(@border_parts, @covers, &Map.put(&2, &1, @border_sides))

  @covering Enum.reduce(@masks, %{}, fn {short, longs}, acc ->
              Enum.reduce(longs, acc, &Map.update(&2, &1, [short], fn l -> [short | l] end))
            end)

  @doc """
  The allowed longhands a declaration of `prop` resets: `padding` resets
  `padding-top` …; `border` also resets `border-width/style/color`. `[]`
  for a longhand.
  """
  @spec covers(String.t()) :: [String.t()]
  def covers(prop), do: Map.get(@covers, prop, [])

  @doc """
  What a declaration of `prop` at a narrower breakpoint hides of a wider
  one: `covers/1`, plus the sides a `border-width/style/color` changes.
  """
  @spec masks(String.t()) :: [String.t()]
  def masks(prop), do: Map.get(@masks, prop, [])

  @doc "The border properties, which overlap in part (`border-width` vs `border-top`)."
  @spec border_family() :: [String.t()]
  def border_family, do: ["border" | @border_parts ++ @border_sides]

  @doc """
  The properties whose declaration hides `prop` from a wider breakpoint
  (`padding-top` → `[\"padding\"]`).
  """
  @spec covering(String.t()) :: [String.t()]
  def covering(prop), do: Map.get(@covering, prop, [])

  @doc "Whether a document may carry `prop`."
  @spec allowed_property?(term()) :: boolean()
  def allowed_property?(prop) when is_binary(prop), do: prop in @properties
  def allowed_property?(_prop), do: false

  @doc """
  Whether `group` applies, given the node's and its parent's effective
  styles at the breakpoint being edited.
  """
  @spec visible?(map(), map(), map()) :: boolean()
  def visible?(%{when: {:self, prop, values}}, own, _parent), do: Map.get(own, prop) in values

  def visible?(%{when: {:parent, prop, values}}, _own, parent),
    do: Map.get(parent, prop) in values

  def visible?(_group, _own, _parent), do: true
end
