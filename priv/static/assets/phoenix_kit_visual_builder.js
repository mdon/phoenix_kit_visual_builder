// phoenix_kit_visual_builder's LiveView hook bundle. Declared by
// `PhoenixKitVisualBuilder.js_sources/0`; core's `:phoenix_kit_js_sources`
// compiler folds `window.PhoenixKitVisualBuilderHooks` into
// `window.PhoenixKitHooks`. Hand-written, no build step.
//
// One hook, `VisualBuilderEditor`, on the editor's root element. It owns the
// canvas iframe (marked phx-update="ignore", so LiveView never touches its
// document) and everything that happens in it:
//
//   * rendering: the server pushes `vb:render` with the document's HTML and
//     CSS; the CSS goes into a constructable stylesheet (CSSOM, so a strict
//     style-src does not apply) and the HTML is patched into the frame by
//     node id, so scroll position, hover and an in-progress text edit
//     survive every change;
//   * selection chrome drawn inside the frame (outline, hover outline, a
//     small toolbar), and the drop indicator;
//   * pointer-event drag and drop (HTML5 drag events do not cross into an
//     iframe): from the palette, from the layers tree and from the canvas
//     toolbar's handle, onto the canvas or the layers tree;
//   * inline text editing (double-click, plain text);
//   * keyboard shortcuts, in both the page and the frame.
//
// The server holds the document; the hook only reports intents
// (`select`, `drop`, `text_edit`, `delete`, ...) and draws what it is sent.
window.PhoenixKitVisualBuilderHooks = (function () {
  const CLIPBOARD_KEY = "phoenix_kit_visual_builder:clipboard";
  const DRAG_THRESHOLD = 4;
  // Desktop (a device without a frame width) fills the canvas area but is
  // never narrower than this; the other widths come from the server.
  const DESKTOP_MIN = 1280;

  const FRAME_HTML =
    '<!DOCTYPE html><html><head><meta charset="utf-8"></head>' +
    '<body><div id="vb-root"></div><div id="vb-overlay"></div></body></html>';

  // Canvas-only styles: never part of the published page.
  const EDITOR_CSS = `
    html,body{margin:0;padding:0}
    body.vb-dragging,body.vb-dragging *{cursor:grabbing!important;user-select:none!important}
    [data-vb-empty]{min-height:72px;outline:1px dashed #94a3b8;outline-offset:-4px}
    [data-vb-empty]::after{content:"Drop elements here";display:flex;align-items:center;justify-content:center;
      flex:1 1 auto;min-height:56px;color:#94a3b8;font:500 12px/1.2 system-ui,sans-serif;pointer-events:none}
    [data-vb-unknown]{padding:12px;border:1px dashed #f59e0b;color:#92400e;font:12px/1.4 system-ui,sans-serif}
    [data-vb-editing]{outline:2px solid #6366f1!important;outline-offset:2px;cursor:text}
    #vb-overlay{position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2147483646}
    .vb-ov-box{position:absolute;box-sizing:border-box;pointer-events:none;display:none}
    .vb-ov-hover{border:1px dashed #6366f1}
    .vb-ov-sel{border:2px solid #6366f1}
    .vb-ov-tag{position:absolute;display:none;pointer-events:none;background:#6366f1;color:#fff;
      font:600 10px/1 system-ui,sans-serif;padding:3px 5px;border-radius:3px;white-space:nowrap}
    .vb-ov-bar{position:absolute;display:none;align-items:center;pointer-events:auto;background:#4f46e5;color:#fff;
      border-radius:4px;font:600 11px/1 system-ui,sans-serif;box-shadow:0 2px 6px rgba(0,0,0,.25);overflow:hidden}
    .vb-ov-bar span{padding:0 6px;white-space:nowrap}
    .vb-ov-bar button{all:unset;display:flex;align-items:center;justify-content:center;width:22px;height:22px;cursor:pointer;touch-action:none}
    .vb-ov-bar button:hover{background:rgba(255,255,255,.2)}
    .vb-ov-bar button[data-act="move"]{cursor:grab}
    .vb-ov-bar svg{width:14px;height:14px}
    body.vb-dragging .vb-ov-bar{pointer-events:none}
    .vb-ov-drop{position:absolute;display:none;pointer-events:none;background:#16a34a;border-radius:2px}
    body{-webkit-touch-callout:none}
    .vb-ov-zone{position:absolute;pointer-events:none;background:#f59e0b;border-radius:1px}
    .vb-ov-area{position:absolute;pointer-events:none;box-sizing:border-box}
    .vb-ov-area.vb-padding{background:rgba(34,197,94,.35)}
    .vb-ov-area.vb-margin{background:rgba(249,115,22,.35)}
    .vb-ov-area.vb-border{background:rgba(234,179,8,.6)}
    .vb-ov-area.vb-radius{border:2px solid #6366f1;background:rgba(99,102,241,.15)}
    .vb-ov-drop.vb-inside{background:rgba(22,163,74,.08);border:2px solid #16a34a;border-radius:0;box-sizing:border-box}
  `;

  // The right-click menu, drawn in the page; daisyUI's theme colours when
  // the page has them.
  const MENU_CSS = `
    .vb-cm{position:fixed;z-index:2147483000;min-width:220px;max-width:340px;overflow:auto;box-sizing:border-box;
      background:var(--color-base-100,#fff);color:var(--color-base-content,#1f2937);
      border:1px solid var(--color-base-300,#e5e7eb);border-radius:10px;box-shadow:0 12px 32px rgba(0,0,0,.2);
      padding:4px;font:13px/1.3 system-ui,-apple-system,"Segoe UI",sans-serif;outline:none;user-select:none}
    .vb-cm-head{padding:6px 8px 6px;border-bottom:1px solid var(--color-base-300,#e5e7eb);margin-bottom:4px}
    .vb-cm-title{font-weight:600}
    .vb-cm-sub{display:flex;flex-wrap:wrap;align-items:center;gap:6px;margin-top:3px;font-size:11px}
    .vb-cm-sub>span:first-child:not(.vb-cm-bp){opacity:.7}
    .vb-cm-bp{padding:1px 7px;border-radius:999px;background:var(--color-base-200,#f3f4f6);font-size:10px;font-weight:600}
    .vb-cm-bp.vb-narrow{background:var(--color-warning,#f59e0b);color:var(--color-warning-content,#fff)}
    .vb-cm-item{display:flex;align-items:center;gap:8px;padding:6px 8px;border-radius:6px;cursor:default;outline:none}
    .vb-cm-item:focus,.vb-cm-item.vb-open{background:var(--color-base-200,#f3f4f6)}
    .vb-cm-item[aria-disabled=true]{opacity:.45}
    .vb-cm-item.vb-danger{color:var(--color-error,#dc2626)}
    .vb-cm-check{width:12px;flex:none;text-align:center;font-size:12px}
    .vb-cm-label{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
    .vb-cm-hint,.vb-cm-kbd{font-size:11px;opacity:.6;white-space:nowrap;max-width:9rem;overflow:hidden;text-overflow:ellipsis}
    .vb-cm-kbd{font-family:ui-monospace,monospace;opacity:.45}
    .vb-cm-arrow{opacity:.55;font-size:15px;line-height:1}
    .vb-cm-sep{height:1px;margin:4px 6px;background:var(--color-base-300,#e5e7eb)}
    .vb-cm-heading{font-size:10px;font-weight:600;text-transform:uppercase;letter-spacing:.05em;opacity:.55;padding:8px 8px 2px}
    .vb-cm.vb-sheet{left:0;right:0;bottom:0;top:auto;width:100%;max-width:none;max-height:75vh;border-radius:14px 14px 0 0;
      padding:6px 6px calc(10px + env(safe-area-inset-bottom))}
    .vb-sheet .vb-cm-item{padding:12px;min-height:44px;box-sizing:border-box;font-size:15px}
    .vb-sheet .vb-cm-hint{font-size:13px}
    .vb-cm-item.vb-back{font-weight:600}
  `;

  function adoptMenuCss() {
    if (window.__vbMenuCss) return;
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(MENU_CSS);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
      window.__vbMenuCss = true;
    } catch (_e) {
      /* very old browser: the menu still works, unstyled */
    }
  }

  const ICONS = {
    up: '<svg viewBox="0 0 20 20" fill="currentColor"><path d="M10 4l5 5h-3v7H8V9H5z"/></svg>',
    move: '<svg viewBox="0 0 20 20" fill="currentColor"><circle cx="7" cy="5" r="1.5"/><circle cx="13" cy="5" r="1.5"/><circle cx="7" cy="10" r="1.5"/><circle cx="13" cy="10" r="1.5"/><circle cx="7" cy="15" r="1.5"/><circle cx="13" cy="15" r="1.5"/></svg>',
    copy: '<svg viewBox="0 0 20 20" fill="currentColor"><path d="M7 3h8a2 2 0 012 2v8h-2V5H7z"/><rect x="3" y="7" width="10" height="10" rx="2"/></svg>',
    more: '<svg viewBox="0 0 20 20" fill="currentColor"><circle cx="4" cy="10" r="1.8"/><circle cx="10" cy="10" r="1.8"/><circle cx="16" cy="10" r="1.8"/></svg>',
    trash: '<svg viewBox="0 0 20 20" fill="currentColor"><path d="M8 3h4l1 1h4v2H3V4h4zM5 7h10l-1 10H6z"/></svg>'
  };

  // ── patching ────────────────────────────────────────────────────────

  function nodeKey(node) {
    return node.nodeType === 1 ? node.getAttribute("data-vb-id") : null;
  }

  function sameKind(a, b) {
    return a.nodeType === b.nodeType && (a.nodeType !== 1 || a.tagName === b.tagName);
  }

  function morphChildren(fromParent, toParent, editing) {
    const keyed = new Map();
    for (let n = fromParent.firstChild; n; n = n.nextSibling) {
      const k = nodeKey(n);
      if (k) keyed.set(k, n);
    }

    let cursor = fromParent.firstChild;
    for (const toKid of Array.from(toParent.childNodes)) {
      const k = nodeKey(toKid);
      let match = null;
      if (k) {
        match = keyed.get(k) || null;
        if (match) keyed.delete(k);
      } else if (cursor && !nodeKey(cursor) && sameKind(cursor, toKid)) {
        match = cursor;
      }

      if (match) {
        if (match === cursor) cursor = cursor.nextSibling;
        else fromParent.insertBefore(match, cursor);
        morphNode(match, toKid, editing);
      } else {
        fromParent.insertBefore(fromParent.ownerDocument.importNode(toKid, true), cursor);
      }
    }

    while (cursor) {
      const next = cursor.nextSibling;
      fromParent.removeChild(cursor);
      cursor = next;
    }
  }

  function morphNode(from, to, editing) {
    if (from === editing) return;

    if (!sameKind(from, to)) {
      from.replaceWith(from.ownerDocument.importNode(to, true));
      return;
    }

    if (from.nodeType !== 1) {
      if (from.nodeValue !== to.nodeValue) from.nodeValue = to.nodeValue;
      return;
    }

    for (const attr of Array.from(from.attributes)) {
      if (!to.hasAttribute(attr.name)) from.removeAttribute(attr.name);
    }
    for (const attr of Array.from(to.attributes)) {
      if (from.getAttribute(attr.name) !== attr.value) from.setAttribute(attr.name, attr.value);
    }

    morphChildren(from, to, editing);
  }

  // The text of an element being edited, as the user typed it: text nodes
  // as they are, <br> and block boundaries as line breaks. Not innerText,
  // which applies CSS (text-transform: uppercase would be saved upper-cased).
  function plainText(el) {
    let out = "";
    const walk = (node) => {
      for (let n = node.firstChild; n; n = n.nextSibling) {
        if (n.nodeType === 3) {
          out += n.nodeValue;
        } else if (n.nodeType === 1) {
          if (n.tagName === "BR") {
            out += "\n";
          } else {
            const block = /^(DIV|P)$/.test(n.tagName);
            if (block && out !== "" && !out.endsWith("\n")) out += "\n";
            walk(n);
          }
        }
      }
    };
    walk(el);
    return out.replace(/\n+$/, "");
  }

  // ── the hook ────────────────────────────────────────────────────────

  const VisualBuilderEditor = {
    mounted() {
      this.iframe = this.el.querySelector("#vb-canvas");
      this.area = this.el.querySelector("#vb-canvas-area");
      this.wrap = this.el.querySelector("#vb-frame-wrap");
      this.breakpoint = this.el.dataset.breakpoint || "base";
      try {
        this.frames = JSON.parse(this.el.dataset.frames || "{}");
      } catch (_e) {
        this.frames = {};
      }
      this.scale = 1;
      this.areaObserver = new ResizeObserver(() => this.fitFrame());
      this.areaObserver.observe(this.area);
      this.selected = null;
      this.hovered = null;
      this.editing = null;
      this.drag = null;
      this.pending = null;
      this.suppressClick = false;
      this.frameReady = false;
      this.queued = null;

      this.onKey = (e) => this.handleKey(e, document);
      this.onPointerMove = (e) => {
        this.moveLongPress(e, false);
        this.pointerMove(e, false);
      };
      this.onPointerUp = (e) => {
        this.cancelLongPress();
        this.pointerUp(e, false);
      };
      this.onPointerCancel = () => {
        this.cancelLongPress();
        this.cancelPointer();
      };
      this.onPointerDown = (e) => {
        this.startLongPress(e, false);
        this.pointerDownParent(e);
      };
      this.onContextMenu = (e) => this.pageContextMenu(e);
      this.onOutside = (e) => this.menuOutside(e);
      this.onWindowChange = () => this.closeMenu(false);
      // The last few pointer positions while a menu is open: where the
      // mouse is heading decides whether a submenu may switch yet.
      this.onMenuTrail = (e) => {
        if (!this.menuState) return;
        const trail = this.menuTrail || (this.menuTrail = []);
        trail.push({ x: e.clientX, y: e.clientY });
        if (trail.length > 4) trail.shift();
      };
      this.onScroll = (e) => {
        if (performance.now() < (this.quietScroll || 0)) return;
        const t = e.target;
        if (this.menuState && !(t && t.closest && t.closest(".vb-cm"))) this.closeMenu(false);
      };
      // Focus moving into the canvas frame also blurs the page's window
      // (a tap's release does that): only leaving the page closes the menu.
      this.onWindowBlur = () =>
        setTimeout(() => {
          if (document.activeElement !== this.iframe) this.closeMenu(false);
        }, 0);
      adoptMenuCss();
      this.onClickCapture = (e) => {
        if (this.suppressClick) {
          e.preventDefault();
          e.stopPropagation();
          this.suppressClick = false;
        }
      };

      window.addEventListener("keydown", this.onKey);
      this.el.addEventListener("pointerdown", this.onPointerDown);
      this.el.addEventListener("contextmenu", this.onContextMenu);
      document.addEventListener("pointerdown", this.onOutside, true);
      window.addEventListener("resize", this.onWindowChange);
      window.addEventListener("blur", this.onWindowBlur);
      document.addEventListener("scroll", this.onScroll, true);
      document.addEventListener("mousemove", this.onMenuTrail, true);
      this.el.addEventListener("click", this.onClickCapture, true);
      window.addEventListener("pointermove", this.onPointerMove);
      window.addEventListener("pointerup", this.onPointerUp);
      window.addEventListener("pointercancel", this.onPointerCancel);

      this.handleEvent("vb:render", (payload) => this.render(payload));
      this.handleEvent("vb:select", ({ id }) => {
        this.selected = id;
        this.drawSelection();
        this.revealLayer(id);
      });
      this.handleEvent("vb:clipboard", ({ node }) => {
        try {
          window.localStorage.setItem(CLIPBOARD_KEY, JSON.stringify(node));
        } catch (_e) {
          /* storage unavailable: copy is a no-op */
        }
      });
      this.handleEvent("vb:edit_text", ({ id }) => {
        const el = this.nodeEl(id);
        if (el && el.hasAttribute("data-vb-text") && !this.editing) {
          // After the panel switch has shown the canvas.
          setTimeout(() => this.startEditing(el), 30);
        }
      });
      this.handleEvent("vb:focus_field", ({ name }) => {
        setTimeout(() => {
          const field = this.el.querySelector('[name="' + CSS.escape(name) + '"]');
          if (field) {
            this.quietScroll = performance.now() + 400;
            field.scrollIntoView({ block: "center" });
            field.focus();
          }
        }, 30);
      });
      this.handleEvent("vb:breakpoint", ({ bp }) => {
        this.closeMenu(false);
        this.breakpoint = bp;
        this.fitFrame();
      });

      this.iframe.addEventListener("load", () => this.setupFrame());
      this.iframe.srcdoc = FRAME_HTML;
    },

    reconnected() {
      // The server mounted afresh: ask for the document again.
      if (this.frameReady) this.pushEvent("canvas_ready", {});
    },

    destroyed() {
      this.closeMenu(false);
      this.cancelLongPress();
      document.removeEventListener("pointerdown", this.onOutside, true);
      window.removeEventListener("resize", this.onWindowChange);
      window.removeEventListener("blur", this.onWindowBlur);
      document.removeEventListener("scroll", this.onScroll, true);
      document.removeEventListener("mousemove", this.onMenuTrail, true);
      if (this.dropReleaseGuard) this.dropReleaseGuard();
      window.removeEventListener("keydown", this.onKey);
      window.removeEventListener("pointermove", this.onPointerMove);
      window.removeEventListener("pointerup", this.onPointerUp);
      window.removeEventListener("pointercancel", this.onPointerCancel);
      if (this.resizeObserver) this.resizeObserver.disconnect();
      if (this.areaObserver) this.areaObserver.disconnect();
      this.endDrag();
    },

    // ── frame ─────────────────────────────────────────────────────────

    setupFrame() {
      const doc = this.iframe.contentDocument;
      const win = this.iframe.contentWindow;
      if (!doc || !win || !doc.getElementById("vb-root")) return;

      // A reloaded frame (moved in the DOM, say) is set up again from scratch.
      if (this.resizeObserver) this.resizeObserver.disconnect();
      this.doc = doc;
      this.win = win;
      this.rootEl = doc.getElementById("vb-root");
      this.overlay = doc.getElementById("vb-overlay");

      this.contentSheet = new win.CSSStyleSheet();
      const editorSheet = new win.CSSStyleSheet();
      editorSheet.replaceSync(EDITOR_CSS);
      doc.adoptedStyleSheets = [this.contentSheet, editorSheet];

      this.overlay.innerHTML =
        '<div class="vb-ov-box vb-ov-hover"></div>' +
        '<div class="vb-ov-tag"></div>' +
        '<div class="vb-ov-box vb-ov-sel"></div>' +
        '<div class="vb-ov-bar">' +
        '<span data-label></span>' +
        '<button type="button" data-act="parent" title="Select parent">' + ICONS.up + "</button>" +
        '<button type="button" data-act="move" title="Drag to move">' + ICONS.move + "</button>" +
        '<button type="button" data-act="duplicate" title="Duplicate">' + ICONS.copy + "</button>" +
        '<button type="button" data-act="delete" title="Delete">' + ICONS.trash + "</button>" +
        '<button type="button" data-act="menu" title="More (right-click)" aria-haspopup="menu">' + ICONS.more + "</button>" +
        "</div>" +
        '<div class="vb-ov-drop"></div>';

      this.hoverBox = this.overlay.querySelector(".vb-ov-hover");
      this.hoverTag = this.overlay.querySelector(".vb-ov-tag");
      this.selBox = this.overlay.querySelector(".vb-ov-sel");
      this.bar = this.overlay.querySelector(".vb-ov-bar");
      this.barLabel = this.bar.querySelector("[data-label]");
      this.dropBox = this.overlay.querySelector(".vb-ov-drop");

      doc.addEventListener("click", (e) => this.frameClick(e));
      doc.addEventListener("dblclick", (e) => this.frameDblClick(e));
      doc.addEventListener("mouseover", (e) => this.frameHover(e));
      doc.addEventListener("mouseleave", () => this.setHover(null));
      doc.addEventListener("keydown", (e) => this.handleKey(e, doc));
      doc.addEventListener("pointerdown", (e) => {
        this.menuOutside(e);
        this.startLongPress(e, true);
        this.pointerDownFrame(e);
      });
      doc.addEventListener("pointermove", (e) => {
        this.moveLongPress(e, true);
        this.pointerMove(e, true);
      });
      doc.addEventListener("pointerup", (e) => {
        this.cancelLongPress();
        this.pointerUp(e, true);
      });
      doc.addEventListener("pointercancel", () => {
        this.cancelLongPress();
        this.cancelPointer();
      });
      doc.addEventListener("contextmenu", (e) => this.frameContextMenu(e));
      win.addEventListener(
        "scroll",
        () => {
          this.cancelLongPress();
          this.closeMenu(false);
          this.drawSelection();
        },
        { passive: true }
      );
      win.addEventListener("resize", () => this.drawSelection());

      this.resizeObserver = new ResizeObserver(() => this.drawSelection());
      this.resizeObserver.observe(doc.body);

      this.frameReady = true;
      if (this.queued) {
        this.render(this.queued);
        this.queued = null;
      }
      this.pushEvent("canvas_ready", {});
    },

    render({ html, css, selected }) {
      if (!this.frameReady) {
        this.queued = { html, css, selected };
        return;
      }

      this.lastRender = { html, css, selected };
      this.contentSheet.replaceSync(css);
      const tpl = this.doc.createElement("template");
      tpl.innerHTML = html;
      const editing = this.editing;
      const draft = editing && plainText(editing);
      morphChildren(this.rootEl, tpl.content, editing);

      if (editing && !editing.isConnected) {
        // The render replaced the element being edited (it moved, say):
        // keep the typing rather than lose it with the old element.
        this.editing = null;
        if (this.editingDone) this.editingDone(draft);
      } else if (editing) {
        this.renderSkipped = true;
      }
      if (this.hovered && !this.hovered.isConnected) this.hovered = null;
      if (this.menuState) {
        const t = this.menuState.target;
        if (t.surface === "node" && !this.nodeEl(t.id)) this.closeMenu(false);
        else if (t.surface === "node") this.drawZone(t.id, t.zone);
      }
      this.selected = selected;
      this.drawSelection();
      this.revealLayer(selected);
    },

    // Each device is shown at its real width so the page's own media
    // queries apply as they will on that device; when the canvas area is
    // narrower, the frame is scaled down to fit. Desktop takes the area's
    // width, but never less than DESKTOP_MIN.
    fitFrame() {
      if (!this.area) return;
      const cs = getComputedStyle(this.area);
      const availW = this.area.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
      const availH = this.area.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom);
      if (availW <= 0 || availH <= 0) return;

      const width = this.frames[this.breakpoint] || Math.max(availW, DESKTOP_MIN);
      const scale = Math.min(1, availW / width);
      this.scale = scale;

      Object.assign(this.iframe.style, {
        width: width + "px",
        height: availH / scale + "px",
        transform: scale < 1 ? "scale(" + scale + ")" : ""
      });
      this.wrap.style.width = Math.round(width * scale) + "px";
      this.wrap.style.height = availH + "px";
      const label = scale < 1 ? width + "px · " + Math.round(scale * 100) + "%" : width + "px";
      this.wrap.title = label;
      const zoom = this.el.querySelector("#vb-zoom");
      if (zoom) zoom.textContent = label;
      this.drawSelection();
    },

    nodeEl(id) {
      return id && this.doc ? this.doc.querySelector('[data-vb-id="' + CSS.escape(id) + '"]') : null;
    },

    rectOf(el) {
      const r = el.getBoundingClientRect();
      return {
        left: r.left + this.win.scrollX,
        top: r.top + this.win.scrollY,
        width: r.width,
        height: r.height
      };
    },

    place(box, r) {
      box.style.display = "block";
      box.style.left = r.left + "px";
      box.style.top = r.top + "px";
      box.style.width = r.width + "px";
      box.style.height = r.height + "px";
    },

    typeLabel(el) {
      const tag = el.tagName.toLowerCase();
      const type = el.getAttribute("data-vb-type") || tag;
      if (type === "root") return "Page";
      return type === tag ? tag : type.charAt(0).toUpperCase() + type.slice(1) + " · " + tag;
    },

    drawSelection() {
      if (!this.frameReady) return;
      const el = this.nodeEl(this.selected);
      if (!el) {
        this.selBox.style.display = "none";
        this.bar.style.display = "none";
      } else {
        const r = this.rectOf(el);
        this.place(this.selBox, r);
        const isRoot = el.getAttribute("data-vb-type") === "root";
        this.barLabel.textContent = this.typeLabel(el);
        for (const button of this.bar.querySelectorAll("button")) {
          button.style.display = isRoot && button.getAttribute("data-act") !== "menu" ? "none" : "";
        }
        this.bar.style.display = "flex";
        const barHeight = 22;
        const top = r.top - barHeight >= this.win.scrollY ? r.top - barHeight : r.top;
        this.bar.style.left = Math.max(0, r.left) + "px";
        this.bar.style.top = top + "px";
      }
      this.setHover(this.hovered);
    },

    setHover(el) {
      this.hovered = el;
      if (!this.frameReady) return;
      if (!el || !el.isConnected || el === this.nodeEl(this.selected) || this.drag) {
        this.hoverBox.style.display = "none";
        this.hoverTag.style.display = "none";
        return;
      }
      const r = this.rectOf(el);
      this.place(this.hoverBox, r);
      const left = r.left;
      const top = Math.max(this.win.scrollY, r.top - 16);
      // Where the selection's bar already sits, its label would be covered:
      // show the outline only.
      const bar = this.bar.style.display !== "none" && this.bar.getBoundingClientRect();
      const barTop = bar && bar.top + this.win.scrollY;
      const barLeft = bar && bar.left + this.win.scrollX;
      const clash = bar && Math.abs(barTop - top) < 20 && left < barLeft + bar.width && left + 120 > barLeft;
      this.hoverTag.textContent = this.typeLabel(el);
      this.hoverTag.style.display = clash ? "none" : "block";
      this.hoverTag.style.left = left + "px";
      this.hoverTag.style.top = top + "px";
    },

    revealLayer(id) {
      const row = id && document.getElementById("vb-layer-" + id);
      if (row && row.firstElementChild) {
        // Only a row out of sight scrolls; the scroll that brings it in
        // (the panel's, or the page's around it, smooth or not) must not
        // close the menu being opened.
        const r = row.firstElementChild.getBoundingClientRect();
        const panel = document.getElementById("vb-layers");
        const p = panel ? panel.getBoundingClientRect() : { top: 0, bottom: window.innerHeight };
        const inView = r.top >= Math.max(p.top, 0) && r.bottom <= Math.min(p.bottom, window.innerHeight);
        if (!inView) this.quietScroll = performance.now() + 800;
        row.firstElementChild.scrollIntoView({ block: "nearest" });
      }
    },

    // ── frame events ──────────────────────────────────────────────────

    frameClick(e) {
      if (this.suppressClick) {
        this.suppressClick = false;
        return;
      }

      const button = e.target.closest && e.target.closest(".vb-ov-bar button");
      if (button) {
        e.preventDefault();
        const act = button.getAttribute("data-act");
        if (act === "parent") this.pushEvent("select_parent", {});
        if (act === "duplicate") this.pushEvent("duplicate", {});
        if (act === "delete") this.pushEvent("delete", {});
        if (act === "menu") {
          const r = button.getBoundingClientRect();
          const fr = this.iframe.getBoundingClientRect();
          this.openMenuForSelected({ x: fr.left + r.left * this.scale, y: fr.top + r.bottom * this.scale + 2 });
        }
        return;
      }

      if (this.editing && this.editing.contains(e.target)) return;
      const node = e.target.closest && e.target.closest("[data-vb-id]");
      e.preventDefault();
      if (node) this.pushEvent("select", { id: node.getAttribute("data-vb-id") });
    },

    frameHover(e) {
      if (this.drag) return;
      const node = e.target.closest && e.target.closest("[data-vb-id]");
      if (node !== this.hovered) this.setHover(node);
    },

    frameDblClick(e) {
      const el = e.target.closest && e.target.closest("[data-vb-text]");
      if (!el || this.editing) return;
      e.preventDefault();
      this.startEditing(el);
    },

    // ── inline text editing ───────────────────────────────────────────

    startEditing(el) {
      this.editing = el;
      this.renderSkipped = false;
      const original = plainText(el);
      const originalHtml = el.innerHTML;
      const id = el.getAttribute("data-vb-id");
      const singleLine = el.getAttribute("data-vb-type") === "heading";

      try {
        el.contentEditable = "plaintext-only";
      } catch (_e) {
        el.contentEditable = "true";
      }
      if (el.contentEditable !== "plaintext-only") el.contentEditable = "true";
      el.setAttribute("data-vb-editing", "");
      el.focus();

      const range = this.doc.createRange();
      range.selectNodeContents(el);
      const sel = this.win.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);

      const finish = (commit) => {
        el.removeEventListener("blur", onBlur);
        el.removeEventListener("keydown", onKeyDown);
        el.removeEventListener("paste", onPaste);
        el.removeAttribute("contenteditable");
        el.removeAttribute("data-vb-editing");
        this.editing = null;
        this.editingDone = null;
        const text = plainText(el);
        if (commit && text !== original) {
          // The server answers with a render that includes this text.
          this.pushEvent("text_edit", { id, text });
        } else {
          if (!commit) el.innerHTML = originalHtml;
          // A render that arrived meanwhile left this element alone: show it now.
          if (this.renderSkipped && this.lastRender) {
            this.render({ ...this.lastRender, selected: this.selected });
          }
        }
        this.renderSkipped = false;
        this.drawSelection();
      };
      // Called by render() when it replaced the element mid-edit.
      this.editingDone = (draft) => {
        el.removeEventListener("blur", onBlur);
        el.removeEventListener("keydown", onKeyDown);
        el.removeEventListener("paste", onPaste);
        this.editingDone = null;
        this.renderSkipped = false;
        if (draft !== original) this.pushEvent("text_edit", { id, text: draft });
      };
      const onBlur = () => finish(true);
      const onKeyDown = (ev) => {
        ev.stopPropagation();
        if (ev.key === "Escape") {
          ev.preventDefault();
          finish(false);
        } else if (ev.key === "Enter" && (singleLine || ev.metaKey || ev.ctrlKey) && !ev.shiftKey) {
          ev.preventDefault();
          el.blur();
        }
      };
      // Plain text only, whatever the clipboard holds.
      const onPaste = (ev) => {
        ev.preventDefault();
        const text = (ev.clipboardData && ev.clipboardData.getData("text/plain")) || "";
        this.doc.execCommand("insertText", false, text);
      };
      el.addEventListener("blur", onBlur);
      el.addEventListener("keydown", onKeyDown);
      el.addEventListener("paste", onPaste);
    },

    // ── right-click menus ─────────────────────────────────────────────
    //
    // Right-click (long-press on touch, the menu key or Shift+F10, or the
    // "⋯" button) asks the server for the menu of what is under the
    // pointer; the reply is drawn here, in the page, with textContent only.
    // On the canvas the menu also depends on where on the element the
    // pointer is: near an edge it offers that side's padding, margin and
    // border, near a corner that corner's radius. Shift+right-click and
    // right-click in text being edited keep the browser's own menu.

    hasClipboard() {
      try {
        return !!window.localStorage.getItem(CLIPBOARD_KEY);
      } catch (_e) {
        return false;
      }
    },

    // Which part of `el` the frame point (x, y) is on.
    zoneAt(el, x, y) {
      if (el.getAttribute("data-vb-type") === "root") return "body";
      const r = el.getBoundingClientRect();
      const s = this.scale || 1;
      // Bands are about 10 screen pixels, whatever the zoom, and never more
      // than a fifth of the element.
      const bandX = Math.min(10 / s, r.width * 0.2);
      const bandY = Math.min(10 / s, r.height * 0.2);
      const edgesX = r.width * s >= 24;
      const edgesY = r.height * s >= 24;
      const corners = r.width * s >= 32 && r.height * s >= 32;
      const px = x - r.left;
      const py = y - r.top;
      const left = edgesX && px < bandX;
      const right = edgesX && px > r.width - bandX;
      const top = edgesY && py < bandY;
      const bottom = edgesY && py > r.height - bandY;
      const v = top ? "top" : bottom ? "bottom" : null;
      const h = left ? "left" : right ? "right" : null;
      if (v && h) {
        if (corners) return v + "-" + h;
        const dv = top ? py : r.height - py;
        const dh = left ? px : r.width - px;
        return dv <= dh ? v : h;
      }
      return v || h || "body";
    },

    // The deepest element whose box holds the frame point. The browser's
    // own hit test skips the rounded-off corners of an element with a
    // radius, which is exactly where a corner menu is wanted.
    nodeAt(target, x, y) {
      let el = (target && target.closest && target.closest("[data-vb-id]")) || this.rootNodeEl();
      for (let depth = 0; el && depth < 64; depth++) {
        let next = null;
        for (const child of el.querySelectorAll(":scope > [data-vb-id]")) {
          const r = child.getBoundingClientRect();
          if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) next = child;
        }
        if (!next) break;
        el = next;
      }
      return el;
    },

    rootNodeEl() {
      return this.rootEl && this.rootEl.querySelector('[data-vb-type="root"]');
    },

    // A menu opened a moment ago by long-press or the menu key: this
    // contextmenu event is that same gesture's echo.
    menuEcho() {
      const echo = this.menuOpenedBy && Date.now() - this.menuOpenedBy < 700;
      if (echo) this.menuOpenedBy = null;
      return echo;
    },

    frameContextMenu(e) {
      // The echo of the menu key (Shift+F10 carries shiftKey) or a
      // long-press: that menu is already open.
      if (this.menuEcho() || this.drag) {
        e.preventDefault();
        return;
      }
      if (e.shiftKey) return;
      if (this.editing && this.editing.contains(e.target)) return;
      const sel = this.win.getSelection();
      if (sel && !sel.isCollapsed && String(sel).trim() !== "") return;
      this.cancelLongPress();
      e.preventDefault();
      const p = this.pagePoint(e, true);
      if (e.target.closest && e.target.closest(".vb-ov-bar")) {
        if (this.selected) this.openMenu({ surface: "node", id: this.selected, zone: "body" }, p);
        return;
      }
      const el = this.nodeAt(e.target, e.clientX, e.clientY);
      if (!el) return;
      const id = el.getAttribute("data-vb-id");
      const zone = this.zoneAt(el, e.clientX, e.clientY);
      this.openMenu({ surface: "node", id, zone }, p);
    },

    // What a right-click on the editor's own panels is about, if anything.
    pageMenuTarget(t) {
      if (!t || !t.closest) return null;
      const row = t.closest("[data-vb-layer-id]");
      if (row) return { surface: "node", id: row.getAttribute("data-vb-layer-id"), zone: "body" };
      const crumb = t.closest("[data-vb-node-id]");
      if (crumb) return { surface: "node", id: crumb.getAttribute("data-vb-node-id"), zone: "body" };
      const tile = t.closest('[data-vb-drag="new"][data-vb-type]');
      if (tile) return { surface: "palette", type: tile.getAttribute("data-vb-type") };
      const prop = t.closest("[data-vb-prop]");
      if (prop) return { surface: "prop", prop: prop.getAttribute("data-vb-prop") };
      return null;
    },

    pageContextMenu(e) {
      if (this.menuEcho() || this.drag) {
        e.preventDefault();
        return;
      }
      if (e.shiftKey) return;
      const t = e.target;
      if (this.menuEl && this.menuEl.contains(t)) {
        e.preventDefault();
        return;
      }
      if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
      const target = this.pageMenuTarget(t);
      if (!target) return;
      e.preventDefault();
      this.cancelLongPress();
      this.openMenu(target, { x: e.clientX, y: e.clientY }, t);
    },

    // Touch: a press held still for half a second. iOS Safari has no
    // contextmenu event; Android has one, which is then ignored.
    startLongPress(e, fromFrame) {
      this.cancelLongPress();
      if (e.pointerType !== "touch" || this.drag) return;
      let target;
      if (fromFrame) {
        if (this.editing && this.editing.contains(e.target)) return;
        const el = this.nodeAt(e.target, e.clientX, e.clientY);
        if (!el) return;
        target = { surface: "node", id: el.getAttribute("data-vb-id"), zone: this.zoneAt(el, e.clientX, e.clientY) };
      } else {
        target = this.pageMenuTarget(e.target);
        if (!target) return;
      }
      const point = this.pagePoint(e, fromFrame);
      const invoker = fromFrame ? null : e.target;
      const pointerId = e.pointerId;
      this.longPress = {
        start: point,
        pointerId,
        timer: setTimeout(() => {
          this.longPress = null;
          if (this.drag) return;
          this.menuOpenedBy = Date.now();
          // The touch's release must not also click what is under it.
          this.suppressClick = true;
          this.releaseGuard(pointerId);
          this.cancelPointer();
          this.openMenu(target, point, invoker, true);
        }, 500)
      };
    },

    // After a long-press the finger is still down: its release (in either
    // document) must not click what is under it; the click that follows
    // it is swallowed, then taps work again.
    // If that release never arrives, the guard stays: frameClick spends it
    // on the next click, so at most one tap is lost.
    releaseGuard(pointerId) {
      if (this.dropReleaseGuard) this.dropReleaseGuard();
      const docs = [window, this.win].filter(Boolean);
      const off = () => {
        docs.forEach((d) => {
          d.removeEventListener("pointerup", done, true);
          d.removeEventListener("pointercancel", done, true);
          d.removeEventListener("pointerdown", fresh, true);
        });
        this.dropReleaseGuard = null;
      };
      // A new primary press: that release was lost (an OS gesture took it).
      const fresh = (e) => {
        // The held finger cannot press again, so any primary press is new
        // (pointer ids may be reused).
        if (e.isPrimary === false) return;
        off();
        this.suppressClick = false;
      };
      const done = (e) => {
        if (e.pointerId !== pointerId) return;
        off();
        setTimeout(() => (this.suppressClick = false), 350);
      };
      docs.forEach((d) => {
        d.addEventListener("pointerup", done, true);
        d.addEventListener("pointercancel", done, true);
        d.addEventListener("pointerdown", fresh, true);
      });
      this.dropReleaseGuard = off;
    },

    // Screen pixels, whichever document the move comes from.
    moveLongPress(e, fromFrame) {
      const lp = this.longPress;
      if (!lp) return;
      if (e.pointerId !== lp.pointerId || this.drag) return this.cancelLongPress();
      const p = this.pagePoint(e, fromFrame);
      if (Math.hypot(p.x - lp.start.x, p.y - lp.start.y) > 8) this.cancelLongPress();
    },

    cancelLongPress() {
      if (this.longPress) clearTimeout(this.longPress.timer);
      this.longPress = null;
    },

    // The menu for the selected element, next to it (keyboard, "⋯").
    openMenuForSelected(anchor) {
      if (!this.selected) return;
      let point = anchor;
      if (!point) {
        const el = this.nodeEl(this.selected);
        const fr = this.iframe.getBoundingClientRect();
        if (el) {
          const r = el.getBoundingClientRect();
          point = { x: fr.left + (r.left + Math.min(24, r.width / 2)) * this.scale, y: fr.top + (r.top + Math.min(24, r.height / 2)) * this.scale };
        } else {
          point = { x: fr.left + 40, y: fr.top + 40 };
        }
      }
      this.openMenu({ surface: "node", id: this.selected, zone: "body" }, point, document.activeElement);
    },

    openMenu(target, point, invoker, touch) {
      this.closeMenu(false);
      const req = (this.menuReq = (this.menuReq || 0) + 1);
      this.menuState = {
        target,
        point,
        touch: !!touch,
        invoker: invoker || null,
        focusBack: document.activeElement,
        levels: []
      };
      if (target.surface === "node") this.drawZone(target.id, target.zone);
      this.pushEvent("menu_open", { target, has_clipboard: this.hasClipboard() }, (reply) => {
        if (req !== this.menuReq || !this.menuState) return;
        if (!reply || !reply.menu) {
          this.closeMenu(false);
          return;
        }
        this.menuState.id = reply.id;
        this.menuState.bp = reply.bp;
        this.showMenu(reply.menu);
      });
    },

    sheetMode() {
      return this.menuState.touch || window.innerWidth < 640;
    },

    showMenu(menu) {
      const state = this.menuState;
      state.menu = menu;
      const panel = this.menuList(menu.items, 0, menu);
      document.body.appendChild(panel);
      this.menuEl = panel;
      if (this.sheetMode()) {
        panel.classList.add("vb-sheet");
      } else {
        this.placeMenu(panel, state.point.x, state.point.y);
      }
      state.levels = [{ el: panel, items: menu.items }];
      this.focusItem(panel, 0);
      this.drawSelection();
    },

    // One menu level: a header (on the first), then the items.
    menuList(items, depth, header) {
      const panel = document.createElement("div");
      panel.className = "vb-cm";
      panel.setAttribute("role", "menu");
      panel.tabIndex = -1;
      panel.addEventListener("keydown", (e) => this.menuKey(e, depth));
      panel.addEventListener("contextmenu", (e) => e.preventDefault());
      // Reached the submenu: whatever was waiting to replace it stays put.
      panel.addEventListener("mouseenter", () => {
        if (depth > 0) clearTimeout(this.submenuTimer);
      });
      if (header) {
        panel.setAttribute("aria-label", header.title || "");
        const head = document.createElement("div");
        head.className = "vb-cm-head";
        const title = document.createElement("div");
        title.className = "vb-cm-title";
        title.textContent = header.title || "";
        head.appendChild(title);
        if (header.context || header.breakpoint) {
          const sub = document.createElement("div");
          sub.className = "vb-cm-sub";
          if (header.context) {
            const ctx = document.createElement("span");
            ctx.textContent = header.context;
            sub.appendChild(ctx);
          }
          if (header.breakpoint) {
            const bp = document.createElement("span");
            bp.className = "vb-cm-bp" + (this.menuState.bp && this.menuState.bp !== "base" ? " vb-narrow" : "");
            bp.textContent = header.breakpoint;
            bp.title = "Style changes apply here";
            sub.appendChild(bp);
          }
          head.appendChild(sub);
        }
        panel.appendChild(head);
      } else if (this.sheetMode()) {
        const back = this.menuRow({ label: "‹ Back", back: true }, depth);
        panel.appendChild(back);
      }
      for (const item of items) panel.appendChild(this.menuRow(item, depth));
      return panel;
    },

    menuRow(item, depth) {
      if (item.sep) {
        const sep = document.createElement("div");
        sep.className = "vb-cm-sep";
        sep.setAttribute("role", "separator");
        return sep;
      }
      if (item.heading) {
        const h = document.createElement("div");
        h.className = "vb-cm-heading";
        h.textContent = item.heading;
        return h;
      }
      const row = document.createElement("div");
      row.className = "vb-cm-item" + (item.danger ? " vb-danger" : "") + (item.back ? " vb-back" : "");
      row.tabIndex = -1;
      row.setAttribute("role", item.checked !== undefined && !item.items ? "menuitemcheckbox" : "menuitem");
      if (item.checked) row.setAttribute("aria-checked", "true");
      if (item.disabled) row.setAttribute("aria-disabled", "true");
      if (item.items) {
        row.setAttribute("aria-haspopup", "menu");
        row.setAttribute("aria-expanded", "false");
      }
      const check = document.createElement("span");
      check.className = "vb-cm-check";
      check.textContent = item.checked ? "✓" : "";
      const label = document.createElement("span");
      label.className = "vb-cm-label";
      label.textContent = item.label;
      row.append(check, label);
      if (item.hint) {
        const hint = document.createElement("span");
        hint.className = "vb-cm-hint";
        hint.textContent = item.hint;
        row.appendChild(hint);
      }
      if (item.kbd && !this.sheetMode()) {
        const kbd = document.createElement("span");
        kbd.className = "vb-cm-kbd";
        kbd.textContent = item.kbd;
        row.appendChild(kbd);
      }
      if (item.items) {
        const arrow = document.createElement("span");
        arrow.className = "vb-cm-arrow";
        arrow.textContent = "›";
        row.appendChild(arrow);
      }
      row._vbItem = item;
      row.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        this.activateRow(row, depth, false);
      });
      row.addEventListener("mouseenter", () => {
        if (this.sheetMode()) return;
        row.focus({ preventScroll: true });
        this.hoverRow(row, depth);
      });
      // Still on a row whose switch was held back: once the pointer stops
      // heading for the open submenu, switch.
      row.addEventListener("mousemove", () => {
        if (this.aimHeld === row) this.hoverRow(row, depth);
      });
      row.addEventListener("focus", () => this.previewItem(item));
      return row;
    },

    // "Menu aim": the row under the pointer takes over at once (its
    // submenu opens, or the open one closes), unless the pointer is on its
    // way into the open submenu and only crossing this row; then it waits
    // until the pointer stops or turns away.
    hoverRow(row, depth) {
      clearTimeout(this.submenuTimer);
      this.aimHeld = null;
      const state = this.menuState;
      if (!state) return;
      const open = state.levels[depth + 1];
      if (open && open.row === row) return;
      if (open && this.aimingAt(open.el)) {
        this.aimHeld = row;
        this.submenuTimer = setTimeout(() => this.switchRow(row, depth), 300);
        return;
      }
      this.switchRow(row, depth);
    },

    switchRow(row, depth) {
      this.aimHeld = null;
      if (!this.menuState || !row.isConnected || document.activeElement !== row) return;
      const item = row._vbItem;
      if (item && item.items && !item.disabled) this.openSubmenu(row, depth, false);
      else this.closeLevels(depth + 1);
    },

    // Whether the pointer is moving into `panel`: its position now lies in
    // the triangle between where it was a moment ago and the panel's near
    // edge (a little taller, for a hand that is not quite straight).
    aimingAt(panel) {
      const trail = this.menuTrail || [];
      if (trail.length < 2) return false;
      const from = trail[0];
      const now = trail[trail.length - 1];
      if (from.x === now.x && from.y === now.y) return false;
      const r = panel.getBoundingClientRect();
      const nearX = r.left >= now.x ? r.left : r.right;
      const a = { x: nearX, y: r.top - 40 };
      const b = { x: nearX, y: r.bottom + 40 };
      const side = (p, q, t) => (q.x - p.x) * (t.y - p.y) - (q.y - p.y) * (t.x - p.x);
      const d1 = side(from, a, now);
      const d2 = side(a, b, now);
      const d3 = side(b, from, now);
      const neg = d1 < 0 || d2 < 0 || d3 < 0;
      const pos = d1 > 0 || d2 > 0 || d3 > 0;
      return !(neg && pos);
    },

    placeMenu(panel, x, y, besideRect) {
      const vw = window.innerWidth;
      const vh = window.innerHeight;
      panel.style.maxHeight = vh - 16 + "px";
      const w = panel.offsetWidth;
      const h = panel.offsetHeight;
      let left;
      let top;
      if (besideRect) {
        left = besideRect.right - 4;
        if (left + w > vw - 8) left = besideRect.left - w + 4;
        top = besideRect.top - 5;
      } else {
        left = x;
        top = y;
        if (left + w > vw - 8) left = x - w;
        if (top + h > vh - 8) top = y - h;
      }
      panel.style.left = Math.max(8, Math.min(left, vw - w - 8)) + "px";
      panel.style.top = Math.max(8, Math.min(top, vh - h - 8)) + "px";
    },

    menuRows(panel) {
      return Array.from(panel.querySelectorAll(":scope > .vb-cm-item"));
    },

    focusItem(panel, index) {
      const rows = this.menuRows(panel);
      if (!rows.length) {
        panel.focus();
        return;
      }
      // Skip a sheet's "Back" row on the way in.
      let i = index < 0 ? rows.length - 1 : Math.min(index, rows.length - 1);
      if (index === 0 && rows[0].classList.contains("vb-back") && rows.length > 1) i = 1;
      rows[i].focus({ preventScroll: false });
    },

    activateRow(row, depth, fromKey) {
      const item = row._vbItem;
      if (!item) return;
      if (item.back) {
        this.sheetBack();
        return;
      }
      if (item.disabled) return;
      if (item.items) {
        this.openSubmenu(row, depth, true);
        return;
      }
      this.runMenuItem(item);
      void fromKey;
    },

    openSubmenu(row, depth, focusFirst) {
      const item = row._vbItem;
      const state = this.menuState;
      if (!state || !item || !item.items || item.disabled) return;
      if (this.sheetMode()) {
        // A sheet shows one level at a time.
        const current = state.levels[state.levels.length - 1];
        const next = this.menuList(item.items, depth + 1, null);
        next.classList.add("vb-sheet");
        current.el.style.display = "none";
        document.body.appendChild(next);
        state.levels.push({ el: next, items: item.items, row });
        this.focusItem(next, 0);
        return;
      }
      const open = state.levels[depth + 1];
      if (open && open.row === row) {
        if (focusFirst) this.focusItem(open.el, 0);
        return;
      }
      this.closeLevels(depth + 1);
      for (const r of this.menuRows(state.levels[depth].el)) r.setAttribute("aria-expanded", "false");
      if (row.hasAttribute("aria-haspopup")) row.setAttribute("aria-expanded", "true");
      row.classList.add("vb-open");
      const sub = this.menuList(item.items, depth + 1, null);
      document.body.appendChild(sub);
      this.placeMenu(sub, 0, 0, row.getBoundingClientRect());
      state.levels.push({ el: sub, items: item.items, row });
      if (focusFirst) this.focusItem(sub, 0);
    },

    closeLevels(from) {
      const state = this.menuState;
      if (!state) return;
      while (state.levels.length > Math.max(from, 1)) {
        const level = state.levels.pop();
        level.el.remove();
        if (level.row) {
          level.row.classList.remove("vb-open");
          level.row.setAttribute("aria-expanded", "false");
        }
      }
    },

    sheetBack() {
      const state = this.menuState;
      if (!state || state.levels.length < 2) return;
      const level = state.levels.pop();
      level.el.remove();
      const current = state.levels[state.levels.length - 1];
      current.el.style.display = "";
      if (level.row) level.row.focus();
    },

    menuKey(e, depth) {
      const state = this.menuState;
      if (!state) return;
      e.stopPropagation();
      const level = state.levels[state.levels.length - 1];
      const panel = e.currentTarget;
      const rows = this.menuRows(panel);
      const i = rows.indexOf(document.activeElement);
      const move = (to) => {
        e.preventDefault();
        if (rows.length) rows[(to + rows.length) % rows.length].focus();
      };
      switch (e.key) {
        case "ArrowDown":
          return move(i + 1);
        case "ArrowUp":
          return move(i < 0 ? rows.length - 1 : i - 1);
        case "Home":
          return move(0);
        case "End":
          return move(rows.length - 1);
        case "ArrowRight":
          e.preventDefault();
          if (i >= 0 && rows[i]._vbItem.items) this.openSubmenu(rows[i], depth, true);
          return;
        case "ArrowLeft":
          e.preventDefault();
          if (this.sheetMode()) return this.sheetBack();
          if (depth > 0) {
            const row = level.row;
            this.closeLevels(depth);
            if (row) row.focus();
          }
          return;
        case "Enter":
        case " ":
          e.preventDefault();
          if (i >= 0) this.activateRow(rows[i], depth, true);
          return;
        case "Escape":
          e.preventDefault();
          if (state.levels.length > 1) {
            if (this.sheetMode()) return this.sheetBack();
            const row = level.row;
            this.closeLevels(state.levels.length - 1);
            if (row) row.focus();
          } else {
            this.closeMenu(true);
          }
          return;
        case "Tab":
          e.preventDefault();
          this.closeMenu(true);
          return;
        default:
          if (e.key.length === 1 && /\S/.test(e.key) && !e.ctrlKey && !e.metaKey && !e.altKey) {
            // Type-ahead: the next item starting with that letter.
            const ch = e.key.toLowerCase();
            for (let k = 1; k <= rows.length; k++) {
              const row = rows[(i + k) % rows.length];
              const label = (row._vbItem.label || "").toLowerCase();
              if (label.startsWith(ch)) {
                e.preventDefault();
                row.focus();
                return;
              }
            }
          }
      }
    },

    runMenuItem(item) {
      const state = this.menuState;
      if (!state) return;
      const id = state.id;
      const bp = state.bp;
      const point = state.point;
      const touch = state.touch;
      const action = item.action;
      const args = item.args || {};
      this.closeMenu(action !== "edit_text" && action !== "inspect");
      if (action === "noop") return;
      if (action === "retarget") {
        this.openMenu({ surface: "node", id: args.id, zone: "body" }, point, null, touch);
        return;
      }
      const payload = { id, bp, action, args };
      if (action === "paste") {
        let node = null;
        try {
          node = JSON.parse(window.localStorage.getItem(CLIPBOARD_KEY) || "null");
        } catch (_e) {
          node = null;
        }
        if (!node) return;
        payload.node = node;
      }
      this.pushEvent("menu_run", payload);
    },

    closeMenu(restoreFocus) {
      const state = this.menuState;
      this.menuReq = (this.menuReq || 0) + 1;
      clearTimeout(this.submenuTimer);
      this.aimHeld = null;
      this.menuTrail = [];
      if (!state) return;
      for (const level of state.levels) level.el.remove();
      this.menuState = null;
      this.menuEl = null;
      this.clearZone();
      if (restoreFocus) {
        const back = state.invoker && state.invoker.isConnected ? state.invoker : state.focusBack;
        if (back && back.isConnected && back.focus) back.focus({ preventScroll: true });
        else if (this.iframe) this.iframe.focus();
      }
    },

    // Clicks, scrolls and resizes outside the menu close it.
    menuOutside(e) {
      const state = this.menuState;
      if (!state) return;
      if (e.target && e.target.closest && e.target.closest(".vb-cm")) return;
      this.closeMenu(false);
    },

    // The zone the menu is about, marked on the canvas while it is open.
    drawZone(id, zone) {
      this.clearZone();
      if (!this.frameReady || !zone || zone === "body") return;
      const el = this.nodeEl(id);
      if (!el) return;
      const r = this.rectOf(el);
      const t = Math.max(3, 3 / (this.scale || 1));
      const c = Math.max(14, 14 / (this.scale || 1));
      const boxes = {
        top: { left: r.left, top: r.top, width: r.width, height: t },
        bottom: { left: r.left, top: r.top + r.height - t, width: r.width, height: t },
        left: { left: r.left, top: r.top, width: t, height: r.height },
        right: { left: r.left + r.width - t, top: r.top, width: t, height: r.height }
      };
      const parts = [];
      if (boxes[zone]) parts.push(boxes[zone]);
      const [v, h] = zone.split("-");
      if (h) {
        parts.push({ left: h === "left" ? r.left : r.left + r.width - c, top: v === "top" ? r.top : r.top + r.height - t, width: c, height: t });
        parts.push({ left: h === "left" ? r.left : r.left + r.width - t, top: v === "top" ? r.top : r.top + r.height - c, width: t, height: c });
      }
      for (const p of parts) {
        const box = this.doc.createElement("div");
        box.className = "vb-ov-zone";
        this.place(box, p);
        this.overlay.appendChild(box);
      }
    },

    clearZone() {
      if (!this.overlay) return;
      for (const el of this.overlay.querySelectorAll(".vb-ov-zone, .vb-ov-area")) el.remove();
    },

    // While a padding, margin, border or radius item is focused, tint that
    // part of the element's box, like the browser's developer tools.
    previewItem(item) {
      if (!this.overlay) return;
      for (const el of this.overlay.querySelectorAll(".vb-ov-area")) el.remove();
      const state = this.menuState;
      const preview = item && item.preview;
      if (!state || !preview || state.target.surface !== "node") return;
      const el = this.nodeEl(state.target.id);
      if (!el) return;
      const r = this.rectOf(el);
      const cs = this.win.getComputedStyle(el);
      const px = (prop) => parseFloat(cs.getPropertyValue(prop)) || 0;
      const min = 2 / (this.scale || 1);
      const parts = [];
      for (const side of preview.sides || []) {
        if (preview.area === "radius") {
          const [v, h] = side.split("-");
          const raw = cs.getPropertyValue("border-" + side + "-radius").trim().split(/\s+/)[0] || "0";
          const radius = raw.endsWith("%") ? (parseFloat(raw) / 100) * Math.min(r.width, r.height) : parseFloat(raw) || 0;
          // The browser shrinks radii that do not fit; so does the preview.
          const size = Math.max(Math.min(radius, r.width / 2, r.height / 2), 12 / (this.scale || 1));
          parts.push({ left: h === "left" ? r.left : r.left + r.width - size, top: v === "top" ? r.top : r.top + r.height - size, width: size, height: size });
          continue;
        }
        const bw = px("border-" + side + "-width");
        let size;
        let offset;
        if (preview.area === "margin") {
          size = Math.max(px("margin-" + side), min);
          offset = -size;
        } else if (preview.area === "border") {
          size = Math.max(bw, min);
          offset = 0;
        } else {
          size = Math.max(px("padding-" + side), min);
          offset = bw;
        }
        if (side === "top") parts.push({ left: r.left, top: r.top + offset, width: r.width, height: size });
        if (side === "bottom") parts.push({ left: r.left, top: r.top + r.height - offset - size, width: r.width, height: size });
        if (side === "left") parts.push({ left: r.left + offset, top: r.top, width: size, height: r.height });
        if (side === "right") parts.push({ left: r.left + r.width - offset - size, top: r.top, width: size, height: r.height });
      }
      for (const p of parts) {
        const box = this.doc.createElement("div");
        box.className = "vb-ov-area vb-" + preview.area;
        this.place(box, p);
        this.overlay.appendChild(box);
      }
    },

    // ── keyboard ──────────────────────────────────────────────────────

    handleKey(e, sourceDoc) {
      const t = e.target;
      if (this.drag && e.key === "Escape") {
        e.preventDefault();
        const pointerId = this.drag.pointerId;
        this.endDrag();
        // The button is still down: its release must not click what it
        // lands on (a palette button would add an element).
        this.escapedDrag = pointerId;
        return;
      }
      if (this.menuState) {
        // Open, or still on its way: the editor's shortcuts wait.
        if (e.key === "Escape") {
          e.preventDefault();
          this.closeMenu(true);
        }
        return;
      }
      if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
      // In the page, only while nothing outside the editor holds focus.
      if (sourceDoc === document && t && t !== document.body && !this.el.contains(t)) return;
      if (document.querySelector("dialog[open]")) return;

      const mod = e.metaKey || e.ctrlKey;
      const key = e.key.toLowerCase();
      const textSelected = () => {
        const sel = sourceDoc.getSelection && sourceDoc.getSelection();
        return sel && !sel.isCollapsed && String(sel).trim() !== "";
      };

      if (e.key === "ContextMenu" || (e.key === "F10" && e.shiftKey)) {
        e.preventDefault();
        this.menuOpenedBy = Date.now();
        const row = t && t.closest && t.closest("[data-vb-layer-id]");
        if (row) {
          const r = row.getBoundingClientRect();
          this.openMenu({ surface: "node", id: row.getAttribute("data-vb-layer-id"), zone: "body" }, { x: r.left + 24, y: r.bottom }, row);
        } else {
          this.openMenuForSelected();
        }
      } else if ((e.key === "Delete" || e.key === "Backspace") && !mod) {
        e.preventDefault();
        this.pushEvent("delete", {});
      } else if (mod && key === "z") {
        e.preventDefault();
        this.pushEvent(e.shiftKey ? "redo" : "undo", {});
      } else if (mod && key === "y") {
        e.preventDefault();
        this.pushEvent("redo", {});
      } else if (mod && key === "d") {
        e.preventDefault();
        this.pushEvent("duplicate", {});
      } else if (mod && key === "s") {
        e.preventDefault();
        this.pushEvent("save", {});
      } else if (mod && key === "x" && !textSelected() && this.selected) {
        e.preventDefault();
        this.pushEvent("menu_run", { id: this.selected, bp: this.breakpoint, action: "cut", args: {} });
      } else if (mod && key === "c" && !textSelected()) {
        e.preventDefault();
        this.pushEvent("copy", {});
      } else if (mod && key === "v") {
        let node = null;
        try {
          node = JSON.parse(window.localStorage.getItem(CLIPBOARD_KEY) || "null");
        } catch (_e) {
          node = null;
        }
        if (node) {
          e.preventDefault();
          this.pushEvent("paste", { node });
        }
      } else if (e.key === "Escape") {
        this.pushEvent("select_parent", {});
      }
    },

    // ── drag and drop ─────────────────────────────────────────────────

    pointerDownParent(e) {
      // A new press: an escaped drag released outside the window is over,
      // and so is a drag whose release never arrived (a second finger
      // is not primary and leaves the drag alone).
      if (e.isPrimary !== false) this.escapedDrag = null;
      this.abandonStale(e);
      if (e.button !== 0) return;
      const handle = e.target.closest("[data-vb-drag]");
      if (!handle || !this.el.contains(handle)) return;
      const kind = handle.getAttribute("data-vb-drag");
      this.pending = {
        x: e.clientX,
        y: e.clientY,
        pointerId: e.pointerId,
        pointerType: e.pointerType,
        handle,
        source:
          kind === "new"
            ? { kind: "new", type: handle.getAttribute("data-vb-type") }
            : { kind: "node", id: handle.getAttribute("data-vb-id") },
        label: handle.getAttribute("data-vb-label") || "",
        inFrame: false
      };
    },

    pointerDownFrame(e) {
      // A new press: an escaped drag released outside the window is over,
      // and so is a drag whose release never arrived (a second finger
      // is not primary and leaves the drag alone).
      if (e.isPrimary !== false) this.escapedDrag = null;
      this.abandonStale(e);
      if (e.button !== 0) return;
      const handle = e.target.closest && e.target.closest('.vb-ov-bar button[data-act="move"]');
      if (!handle || !this.selected) return;
      e.preventDefault();
      const el = this.nodeEl(this.selected);
      this.pending = {
        x: e.clientX,
        y: e.clientY,
        pointerId: e.pointerId,
        pointerType: e.pointerType,
        handle,
        source: { kind: "node", id: this.selected },
        label: el ? this.typeLabel(el) : "",
        inFrame: true
      };
    },

    // Pointer position in the page's coordinates, whichever document sent it.
    pagePoint(e, fromFrame) {
      if (!fromFrame) return { x: e.clientX, y: e.clientY };
      const r = this.iframe.getBoundingClientRect();
      return { x: r.left + e.clientX * this.scale, y: r.top + e.clientY * this.scale };
    },

    pointerMove(e, fromFrame) {
      const owner = this.drag || this.pending;
      if (owner && owner.pointerId != null && e.pointerId !== owner.pointerId) return;
      if (this.pending && !this.drag) {
        const p = this.pagePoint(e, fromFrame);
        const start = this.pending.inFrame
          ? this.pagePoint({ clientX: this.pending.x, clientY: this.pending.y }, true)
          : { x: this.pending.x, y: this.pending.y };
        if (Math.abs(p.x - start.x) + Math.abs(p.y - start.y) < DRAG_THRESHOLD) return;
        this.beginDrag();
      }
      if (!this.drag) return;
      e.preventDefault();
      const p = this.pagePoint(e, fromFrame);
      this.drag.ghost.style.transform = "translate(" + (p.x + 12) + "px," + (p.y + 12) + "px)";
      this.drag.target = this.resolveTarget(p.x, p.y);
      this.drawDrop(this.drag.target);
    },

    // A new primary press means every earlier press has ended (a mouse
    // reuses its pointer id, so the id cannot tell), whatever the device.
    abandonStale(e) {
      const owner = this.drag || this.pending;
      if (!owner || e.isPrimary === false) return;
      if (owner.pointerType === "mouse") {
        // A mouse drag survives a finger or pen (two devices at once), and a
        // chorded button while the left one is held; a lost mouse release
        // ends with the next mouse press.
        if (e.pointerType !== "mouse") return;
        if (e.buttons & 1 && e.button !== 0) return;
      }
      // A touch or pen press cannot outlive a new primary press.
      this.cancelPointer();
    },

    beginDrag() {
      this.cancelLongPress();
      const pending = this.pending;
      this.pending = null;
      try {
        pending.handle.setPointerCapture(pending.pointerId);
      } catch (_e) {
        /* capture is best effort */
      }

      // Styled through the CSSOM (not a style attribute or Tailwind
      // classes), so a strict CSP and Tailwind's purge leave it alone.
      const ghost = document.createElement("div");
      ghost.textContent = pending.label || "Element";
      Object.assign(ghost.style, {
        position: "fixed",
        left: "0",
        top: "0",
        zIndex: "2147483647",
        pointerEvents: "none",
        padding: "4px 8px",
        borderRadius: "4px",
        background: "#4f46e5",
        color: "#fff",
        font: "600 12px/1.2 system-ui, sans-serif",
        boxShadow: "0 4px 12px rgba(0,0,0,.25)"
      });
      document.body.appendChild(ghost);

      const layerLine = document.createElement("div");
      Object.assign(layerLine.style, {
        position: "fixed",
        zIndex: "2147483646",
        pointerEvents: "none",
        background: "#16a34a",
        borderRadius: "2px",
        display: "none"
      });
      document.body.appendChild(layerLine);

      this.drag = { ...pending, ghost, layerLine, target: null };
      // Capture lost without a release (the handle was patched away, say):
      // end the drag rather than leave the ghost behind.
      this.onLostCapture = (e) => {
        if (this.drag && e.pointerId === this.drag.pointerId) this.endDrag();
      };
      pending.handle.addEventListener("lostpointercapture", this.onLostCapture);
      document.addEventListener("lostpointercapture", this.onLostCapture);
      if (this.doc) this.doc.body.classList.add("vb-dragging");
      this.bodyUserSelect = document.body.style.userSelect;
      document.body.style.userSelect = "none";
      this.setHover(null);
    },

    pointerUp(e, _fromFrame) {
      if (this.escapedDrag != null && e.pointerId === this.escapedDrag) {
        this.escapedDrag = null;
        this.suppressClick = true;
        setTimeout(() => (this.suppressClick = false), 0);
        return;
      }
      const owner = this.drag || this.pending;
      if (owner && owner.pointerId != null && e.pointerId !== owner.pointerId) return;
      if (this.pending) {
        this.pending = null;
        return;
      }
      if (!this.drag) return;
      const { target, source } = this.drag;
      this.suppressClick = true;
      setTimeout(() => (this.suppressClick = false), 0);
      this.endDrag();
      if (target) {
        const payload = { source: source.kind, target: target.id, position: target.position };
        if (source.kind === "new") payload.type = source.type;
        else payload.id = source.id;
        this.pushEvent("drop", payload);
      }
    },

    // The browser took the pointer (a touch scroll, a system gesture):
    // drop nothing.
    cancelPointer() {
      this.escapedDrag = null;
      this.endDrag();
    },

    endDrag() {
      this.pending = null;
      if (!this.drag) return;
      const { handle, pointerId } = this.drag;
      handle.removeEventListener("lostpointercapture", this.onLostCapture);
      document.removeEventListener("lostpointercapture", this.onLostCapture);
      try {
        if (handle.hasPointerCapture && handle.hasPointerCapture(pointerId)) {
          handle.releasePointerCapture(pointerId);
        }
      } catch (_e) {
        /* already released */
      }
      this.drag.ghost.remove();
      this.drag.layerLine.remove();
      if (this.dropBox) this.dropBox.style.display = "none";
      if (this.doc) this.doc.body.classList.remove("vb-dragging");
      document.body.style.userSelect = this.bodyUserSelect || "";
      this.drag = null;
    },

    // What the pointer is over: `{id, position, where, rect}` or null.
    resolveTarget(x, y) {
      const frameRect = this.iframe.getBoundingClientRect();
      if (
        this.frameReady &&
        x >= frameRect.left &&
        x <= frameRect.right &&
        y >= frameRect.top &&
        y <= frameRect.bottom
      ) {
        return this.canvasTarget(
          (x - frameRect.left) / this.scale,
          (y - frameRect.top) / this.scale,
          frameRect.height / this.scale
        );
      }

      const under = document.elementFromPoint(x, y);
      const row = under && under.closest("[data-vb-layer-id]");
      if (row && this.el.contains(row)) return this.layerTarget(row, y);
      return null;
    },

    canvasTarget(ix, iy, frameHeight) {
      // Scroll the canvas when dragging near its top or bottom edge.
      if (iy < 32) this.win.scrollBy(0, -12);
      else if (iy > frameHeight - 32) this.win.scrollBy(0, 12);

      const under = this.doc.elementFromPoint(ix, iy);
      let node = under && under.closest && under.closest("[data-vb-id]");
      if (!node) node = this.rootEl.querySelector('[data-vb-type="root"]');
      if (!node) return null;

      const id = node.getAttribute("data-vb-id");
      if (this.drag.source.kind === "node") {
        const dragged = this.nodeEl(this.drag.source.id);
        if (dragged && dragged.contains(node)) return null;
      }

      const r = node.getBoundingClientRect();
      if (node.getAttribute("data-vb-type") === "root") {
        return { id, position: "inside", where: "canvas", node, rect: r };
      }

      const parent = node.parentElement && node.parentElement.closest("[data-vb-id]");
      let horizontal = false;
      let reversed = false;
      if (parent) {
        const cs = this.win.getComputedStyle(parent);
        if (cs.display.includes("flex")) {
          horizontal = cs.flexDirection.startsWith("row");
          reversed = cs.flexDirection.endsWith("-reverse");
        } else if (cs.display.includes("grid")) {
          horizontal = cs.gridTemplateColumns.trim().split(/\s+/).length > 1;
        }
      }

      // `start` is the side the pointer is on as seen; in a reversed flex
      // container the visual start is the document order's "after".
      const size = horizontal ? r.width : r.height;
      const offset = horizontal ? ix - r.left : iy - r.top;
      const edge = node.hasAttribute("data-vb-container") ? Math.min(14, size * 0.25) : size / 2;
      if (offset >= edge && offset <= size - edge && node.hasAttribute("data-vb-container")) {
        return { id, position: "inside", where: "canvas", node, rect: r, horizontal };
      }
      const start = offset < size / 2;
      const position = start !== reversed ? "before" : "after";
      return { id, position, start, where: "canvas", node, rect: r, horizontal };
    },

    layerTarget(row, y) {
      const id = row.getAttribute("data-vb-layer-id");
      if (this.drag.source.kind === "node") {
        const draggedItem = document.getElementById("vb-layer-" + this.drag.source.id);
        if (draggedItem && draggedItem.contains(row)) return null;
      }
      const r = row.getBoundingClientRect();
      const offset = y - r.top;
      const container = row.getAttribute("data-vb-container") === "true";
      const isRoot = !row.querySelector('[data-vb-drag="node"]');
      let position;
      if (isRoot) position = "inside";
      else if (container) position = offset < r.height * 0.3 ? "before" : offset > r.height * 0.7 ? "after" : "inside";
      else position = offset < r.height / 2 ? "before" : "after";
      return { id, position, where: "layers", rect: r };
    },

    drawDrop(target) {
      const box = this.dropBox;
      const line = this.drag.layerLine;
      if (box) {
        box.style.display = "none";
        box.classList.remove("vb-inside");
      }
      line.style.display = "none";
      if (!target) return;

      if (target.where === "layers") {
        const r = target.rect;
        line.style.display = "block";
        if (target.position === "inside") {
          line.style.left = r.left + "px";
          line.style.top = r.top + "px";
          line.style.width = r.width + "px";
          line.style.height = r.height + "px";
          line.style.opacity = "0.25";
        } else {
          line.style.left = r.left + "px";
          line.style.width = r.width + "px";
          line.style.height = "2px";
          line.style.top = (target.position === "before" ? r.top - 1 : r.bottom - 1) + "px";
          line.style.opacity = "1";
        }
        return;
      }

      const r = this.rectOf(target.node);
      if (target.position === "inside") {
        box.classList.add("vb-inside");
        this.place(box, r);
      } else if (target.horizontal) {
        const left = target.start ? r.left - 2 : r.left + r.width - 1;
        this.place(box, { left, top: r.top, width: 3, height: r.height });
      } else {
        const top = target.start ? r.top - 2 : r.top + r.height - 1;
        this.place(box, { left: r.left, top, width: r.width, height: 3 });
      }
    }
  };

  return { VisualBuilderEditor };
})();
