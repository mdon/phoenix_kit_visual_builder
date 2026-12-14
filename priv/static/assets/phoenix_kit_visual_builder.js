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
    .vb-ov-drop.vb-inside{background:rgba(22,163,74,.08);border:2px solid #16a34a;border-radius:0;box-sizing:border-box}
  `;

  const ICONS = {
    up: '<svg viewBox="0 0 20 20" fill="currentColor"><path d="M10 4l5 5h-3v7H8V9H5z"/></svg>',
    move: '<svg viewBox="0 0 20 20" fill="currentColor"><circle cx="7" cy="5" r="1.5"/><circle cx="13" cy="5" r="1.5"/><circle cx="7" cy="10" r="1.5"/><circle cx="13" cy="10" r="1.5"/><circle cx="7" cy="15" r="1.5"/><circle cx="13" cy="15" r="1.5"/></svg>',
    copy: '<svg viewBox="0 0 20 20" fill="currentColor"><path d="M7 3h8a2 2 0 012 2v8h-2V5H7z"/><rect x="3" y="7" width="10" height="10" rx="2"/></svg>',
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
      this.onPointerMove = (e) => this.pointerMove(e, false);
      this.onPointerUp = (e) => this.pointerUp(e, false);
      this.onPointerCancel = () => this.cancelPointer();
      this.onPointerDown = (e) => this.pointerDownParent(e);
      this.onClickCapture = (e) => {
        if (this.suppressClick) {
          e.preventDefault();
          e.stopPropagation();
          this.suppressClick = false;
        }
      };

      window.addEventListener("keydown", this.onKey);
      this.el.addEventListener("pointerdown", this.onPointerDown);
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
      this.handleEvent("vb:breakpoint", ({ bp }) => {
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
      doc.addEventListener("pointerdown", (e) => this.pointerDownFrame(e));
      doc.addEventListener("pointermove", (e) => this.pointerMove(e, true));
      doc.addEventListener("pointerup", (e) => this.pointerUp(e, true));
      doc.addEventListener("pointercancel", () => this.cancelPointer());
      win.addEventListener("scroll", () => this.drawSelection(), { passive: true });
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
        for (const button of this.bar.querySelectorAll("button")) button.style.display = isRoot ? "none" : "";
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
      if (row && row.firstElementChild) row.firstElementChild.scrollIntoView({ block: "nearest" });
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

      if ((e.key === "Delete" || e.key === "Backspace") && !mod) {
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
      // A new press: an escaped drag released outside the window is over.
      this.escapedDrag = null;
      if (e.button !== 0) return;
      const handle = e.target.closest("[data-vb-drag]");
      if (!handle || !this.el.contains(handle)) return;
      const kind = handle.getAttribute("data-vb-drag");
      this.pending = {
        x: e.clientX,
        y: e.clientY,
        pointerId: e.pointerId,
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
      // A new press: an escaped drag released outside the window is over.
      this.escapedDrag = null;
      if (e.button !== 0) return;
      const handle = e.target.closest && e.target.closest('.vb-ov-bar button[data-act="move"]');
      if (!handle || !this.selected) return;
      e.preventDefault();
      const el = this.nodeEl(this.selected);
      this.pending = {
        x: e.clientX,
        y: e.clientY,
        pointerId: e.pointerId,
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

    beginDrag() {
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
