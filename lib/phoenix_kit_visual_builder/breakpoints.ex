defmodule PhoenixKitVisualBuilder.Breakpoints do
  @moduledoc """
  The responsive breakpoints, in the one place both the editor and the
  renderer read them.

  Desktop-first, the way Elementor, Oxygen and Bricks work by default: the
  `"base"` styles apply everywhere, and each narrower breakpoint overrides
  them below its `max_width`. The renderer emits them in this order
  (base, then tablet, then mobile), so a narrower override always wins.
  """

  @breakpoints [
    %{key: "base", label: "Desktop", icon: "hero-computer-desktop", max_width: nil, frame: nil},
    %{key: "tablet", label: "Tablet", icon: "hero-device-tablet", max_width: 1024, frame: 820},
    %{
      key: "mobile",
      label: "Mobile",
      icon: "hero-device-phone-mobile",
      max_width: 767,
      frame: 390
    }
  ]

  @keys Enum.map(@breakpoints, & &1.key)

  @type t :: %{
          key: String.t(),
          label: String.t(),
          icon: String.t(),
          max_width: pos_integer() | nil,
          frame: pos_integer() | nil
        }

  @doc "Every breakpoint, widest first."
  @spec all() :: [t()]
  def all, do: @breakpoints

  @doc "The breakpoint keys, widest first."
  @spec keys() :: [String.t()]
  def keys, do: @keys

  @doc "The key of the breakpoint every other one inherits from."
  @spec base() :: String.t()
  def base, do: "base"

  @doc "Whether `key` names a breakpoint."
  @spec valid?(term()) :: boolean()
  def valid?(key), do: key in @keys

  @doc "The breakpoint for `key`, or `nil`."
  @spec get(String.t()) :: t() | nil
  def get(key), do: Enum.find(@breakpoints, &(&1.key == key))

  @doc """
  The media query that matches `key`'s screens and no others (for "hide on
  Tablet" and the like, which must not cascade): `"(min-width:1025px)"`
  for Desktop, `"(min-width:768px) and (max-width:1024px)"` for Tablet.
  """
  @spec only_query(String.t()) :: String.t()
  def only_query(key) do
    index = Enum.find_index(@breakpoints, &(&1.key == key))
    bp = Enum.at(@breakpoints, index)
    narrower = Enum.at(@breakpoints, index + 1)

    # Range syntax, so a fractional width (browser zoom: 767.5px) still
    # falls in exactly one range.
    [
      narrower && "(width > #{narrower.max_width}px)",
      bp.max_width && "(width <= #{bp.max_width}px)"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" and ")
  end

  @doc """
  The breakpoints `key` inherits from, nearest first: for `"mobile"` that is
  `["tablet", "base"]`, for `"base"` it is `[]`.
  """
  @spec ancestors(String.t()) :: [String.t()]
  def ancestors(key) do
    @keys
    |> Enum.take_while(&(&1 != key))
    |> Enum.reverse()
  end
end
