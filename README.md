# PhoenixKit Visual Builder

A visual page builder for [PhoenixKit](https://github.com/BeamLabEU/phoenix_kit), in the spirit of
Elementor and Oxygen: assemble pages from components on a live canvas, lay them out with
**CSS Grid and Flexbox**, tune each screen size, and publish them as pages or as the site's front page.

The first release ships three components (**Div**, **Heading**, **Paragraph**) and the machinery the
rest will use: a component behaviour other packages can implement, a document format built for pages,
emails and fragments, and one renderer shared by the editor's canvas and the public page.

## Features

- **Editor:** palette, layers tree, canvas, and inspector (Content / Style / Page).
  - Drag from the palette or the layers tree onto the canvas or the tree, or click a component to add it.
  - Drag a selected element by its handle on the canvas.
  - Double-click text to edit it in place.
  - Undo/redo, duplicate, copy/paste (also between pages), copy/paste styles, full-screen mode.
- **Right-click menus:** right-click anything for its options.
  - On the canvas the menu depends on where you click an element: its body gives the element's actions (insert, duplicate, cut/copy/paste, styles, layout presets, tag or level, turn into, wrap/unwrap, move, hide on this screen size, select a parent, delete); an edge adds that side's padding, margin and border; a corner adds that corner's radius. While the menu is open the edge or corner is marked, and padding, margin, border and radius items tint that part of the box.
  - Layers rows, breadcrumb items, palette tiles and inspector property names have menus too.
  - Long-press on touch screens (a bottom sheet), the menu key or Shift+F10, or the "⋯" button on the selection bar. Shift+right-click and text being edited keep the browser's own menu.
- **Layout:** every Grid and Flexbox property, for the container and for its items:
  - containers: `grid-template-*`, `grid-auto-*`, gaps, alignment
  - items: `grid-column`/`grid-row`/`grid-area`, `flex-grow`/`flex-shrink`/`flex-basis`, `order`, `align-self`/`justify-self`

  Size, spacing, position, typography, background, border and effects too.
- **Responsive:** desktop first, with Tablet (≤ 1024px) and Mobile (≤ 767px) overrides.
  - The device switch resizes the canvas and chooses which screen size you are editing.
  - An inherited value shows as a placeholder, so you can see where it comes from.
- **Variables:** document-level CSS variables (`var(--vb-brand)`). Change one value and the page follows.
- **Draft and publish:** edits save themselves to the draft; **Publish** puts that exact revision live.
  - A second tab or editor cannot silently overwrite newer work: saving pauses and asks.
  - **Preview** opens the draft as a full page (admins only).
- **Front page:** any published page can be made the site's front page.

## Installation

```elixir
{:phoenix_kit_visual_builder, "~> 0.1"}
```

```bash
mix deps.get
mix phoenix_kit.update --yes   # creates phoenix_kit_visual_builder_documents
```

Then turn the module on under **Admin → Modules**. The editor lives at `/admin/visual-builder`,
published pages at `/pages/:slug`.

### Serving the front page

The host keeps its own `/`. To let the builder answer it, add the plug to the `:browser` pipeline,
after any plug that assigns a CSP nonce:

```elixir
pipeline :browser do
  # ...
  plug PhoenixKitVisualBuilder.Web.FrontPage
end
```

On `GET /` it serves the published front page when one is set and the module is on, and otherwise
passes the request on untouched. To answer other paths, use `plug PhoenixKitVisualBuilder.Web.FrontPage, paths: ["/", "/home"]`.

## How it works

- **Document.** A document is one JSONB tree, `%{"schema" => 1, "vars" => %{}, "root" => node}`.
  - Every node has an `id`, a `type`, `props`, per-breakpoint `styles` and `children`.
  - Every edit is a pure function in `PhoenixKitVisualBuilder.Tree`, which also enforces each component's child and parent rules.
  - `Tree.normalize/1` repairs anything read from storage.
- **Styles.** Styles are plain CSS. `PhoenixKitVisualBuilder.Style` accepts:
  - only allowlisted properties, and for keyword properties only their keywords;
  - values with none of `; { } < > \ @ !` and no comments;
  - balanced quotes and parentheses;
  - only functions from a fixed list (maths, colour, gradients, transforms, grid tracks, `var()`). Nothing that loads a resource (`url()`, `image-set()`, …) is on it.
- **Rendering.**
  - Each node gets the class `vb-n-<id>`, and the root also `vb-doc`.
  - Rules are written as `.vb-doc .vb-n-<id>`, so they outrank the small shared baseline and a host's element resets.
  - Media queries come base → tablet → mobile.
- **Canvas.** The canvas is an iframe that the editor's hook fills.
  - The CSS goes in through a constructable stylesheet. The HTML is patched by node id, so scroll position and an in-progress text edit survive every change.
  - The published page is a standalone document with the same CSS, so the canvas and the page look the same.

## Adding components

Implement `PhoenixKitVisualBuilder.Component` (see its docs for a complete example) and register the module.

In the host's config:

```elixir
config :phoenix_kit_visual_builder, components: [MyApp.Builder.Quote]
```

From another PhoenixKit module, add a plain function (it is discovered at runtime):

```elixir
def phoenix_kit_visual_builder_components, do: [MyModule.Builder.Card]
```

A component declares:
- its type id (namespace it: `"my_app.quote"`), label, icon and category;
- which children it takes (`:none`, `:any`, `{:only, types}`), which parents it accepts, and which document kinds;
- its Content-tab fields and its inline-editable text prop;
- `cast_props/1`, which must accept any map;
- optionally `menu_items/2`, extra right-click menu items (each `:select` field gets a submenu without it);
- `render/3`.

A type id can be registered only once. A document that uses a component which is no longer
installed keeps the node: it renders nothing on the page and a placeholder in the editor.

## Development

```bash
mix deps.get
mix test          # needs PostgreSQL; PGDATABASE/PGUSER/PGPASSWORD/PGHOST are honoured
mix precommit
```

Work against a local core checkout with `PHOENIX_KIT_PATH=../phoenix_kit mix deps.get`.

## License

MIT
