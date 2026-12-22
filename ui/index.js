// The shared component system of the minidesktop web apps: Preact with htm (no build step).
// Every app imports from here, never from vendor/ directly. Styles are in ui.css.

import { h, render } from "./vendor/preact.mjs";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "./vendor/hooks.mjs";
import htm from "./vendor/htm.mjs";

export const html = htm.bind(h);
export { render, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState };

const cls = (...names) => names.filter(Boolean).join(" ");

/** variant: "primary" | "ghost" | "icon"; other props go to the <button>. */
export function Button({ variant, class: extra, children, ...props }) {
  return html`<button type="button" class=${cls("ui-btn", variant && `ui-btn-${variant}`, extra)} ...${props}>${children}</button>`;
}

/**
 * The client-side title bar. The apps draw it because compositors such as niri with
 * `prefer-no-csd` leave app windows without one. `onClose` defaults to closing the window.
 * `start` sits before the title, `children` before the close button.
 */
export function TitleBar({ title, titleId, subtitle, subtitleId, start, children, onClose }) {
  return html`<header class="ui-titlebar">
    ${start}
    <div class="ui-title">
      <span id=${titleId} class="ui-title-main" title=${title}>${title}</span>
      <span id=${subtitleId} class="ui-title-sub">${subtitle}</span>
    </div>
    <div class="ui-titlebar-controls">
      ${children}
      <${Button} variant="ghost" class="ui-window-close" title="Close window" aria-label="Close window"
        onClick=${onClose || (() => window.close())}>✕<//>
    </div>
  </header>`;
}

/** buttons: [{ id, label, primary }]. onChoose(id) is called once; Escape chooses "cancel". */
export function Modal({ title, message, buttons, onChoose }) {
  useEffect(() => {
    const onKey = (e) => {
      if (e.key !== "Escape") return;
      e.preventDefault();
      e.stopPropagation();
      onChoose("cancel");
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [onChoose]);
  return html`<div class="ui-modal-backdrop">
    <div class="ui-modal" role="dialog" aria-modal="true">
      <h3>${title}</h3>
      <p>${message}</p>
      <div class="ui-modal-buttons">
        ${buttons.map((b) => html`<${Button} key=${b.id} variant=${b.primary ? "primary" : undefined} onClick=${() => onChoose(b.id)}>${b.label}<//>`)}
      </div>
    </div>
  </div>`;
}

export function Toast({ id, message, kind = "ok", show }) {
  return html`<div id=${id} class=${cls("ui-toast", kind, show && "show")} role="status">${message}</div>`;
}

/**
 * Listens on `target` (an EventTarget, or a ref to an element) while mounted. The handler may
 * change on every render; the listener is added once and always calls the latest one.
 */
export function useEvent(target, type, handler, options) {
  const latest = useRef(handler);
  latest.current = handler;
  useLayoutEffect(() => {
    const el = "current" in target ? target.current : target;
    if (!el) return undefined;
    const listener = (e) => latest.current(e);
    el.addEventListener(type, listener, options);
    return () => el.removeEventListener(type, listener, options);
  }, []);
}

/** options: [{ value, label }]. onChange gets the chosen value; other props go to the <select>. */
export function Select({ options, onChange, ...props }) {
  return html`<select ...${props} onChange=${(e) => onChange(e.target.value)}>
    ${options.map((o) => html`<option key=${o.value} value=${o.value}>${o.label}</option>`)}
  </select>`;
}
