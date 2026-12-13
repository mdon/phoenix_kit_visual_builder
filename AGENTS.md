# phoenix_kit_visual_builder — notes for agents

Workspace rules (git, PRs, releases, migrations) are in the workspace `AGENTS.md`; this file is only
what is particular to this module.

## Map
- `tree.ex` — the document and every edit, pure functions. The editor never changes a tree any other way.
- `style.ex` + `style_schema.ex` — the property allowlist and the value checker. **Every CSS value
  reaches a `<style>` element**: a new control or property goes through `StyleSchema`, never around it;
  a new CSS function goes on `Style`'s `@functions` list only if it cannot load a resource.
- `renderer.ex` — HTML + CSS for both the canvas (`target: :editor`) and the page (`:page`).
  Component output must pass every prop through `ctx.escape`/`ctx.text`.
- `components.ex` + `component.ex` + `components/` — the registry and the behaviour.
- `documents.ex` — storage. Saves are optimistic (`draft_revision`); publish copies one revision.
- `web/editor_live.ex` + `priv/static/assets/phoenix_kit_visual_builder.js` — the editor. The hook
  owns the iframe (`phx-update="ignore"`); the server owns the document.
- `web/front_page.ex` — the host plug for `/`.

## Rules
- Desktop-first breakpoints live only in `Breakpoints`; the renderer emits base → tablet → mobile.
- The canvas and the published page must look the same: page-wide CSS goes in `Renderer`'s baseline,
  never into the editor's hook CSS (that is canvas chrome only).
- Migration steps are immutable once shipped; V2+ goes in `migrations.ex` as a new step.
- Hand-written JS, no build step: check it with `node --check` before committing.
