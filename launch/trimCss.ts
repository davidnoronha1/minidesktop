// Leaves out the styles of Radix components that the page doesn't use, about two thirds of them:
// reading them all takes the browser some 10 ms at every start.

import postcss, { type Rule } from "postcss";
import type { Plugin } from "vite";

/** Whether `script` can make this class: it has the name, or the start that a value is added to
 * (`rt-r-size` for `rt-r-size-2`). A component used later is found the same way. */
function canMake(name: string, script: string): boolean {
  if (name.includes("\\:")) return false; // For one screen width (`md:rt-r-size-2`); the window has one size.
  for (let end = name.length; end > "rt-".length; end = name.lastIndexOf("-", end - 1)) {
    if (new RegExp(`["'\`\\s]${name.slice(0, end)}["'\`\\s]`).test(script)) return true;
  }
  return false;
}

const innermost = /:([\w-]+)\(([^()]*)\)/;
const hasAll = (selector: string, used: (name: string) => boolean) =>
  [...selector.matchAll(/\.((?:\\.|[\w-])+)/g)].every(([, name]) => used(name));

/** Whether all the classes a selector asks for are used; of a list in `:is()` or `:where()`, one is enough. */
function canMatch(selector: string, used: (name: string) => boolean): boolean {
  for (let group = innermost.exec(selector); group; group = innermost.exec(selector)) {
    const [whole, name, list] = group;
    const possible = !["is", "where"].includes(name) || list.split(",").some((one) => hasAll(one, used));
    if (!possible) return false;
    selector = selector.replace(whole, "");
  }
  return hasAll(selector, used);
}

export function trimCss(): Plugin {
  return {
    name: "trim-css",
    enforce: "post",
    generateBundle(_, bundle) {
      const files = Object.values(bundle);
      const script = files.map((file) => (file.type === "chunk" && file.isEntry ? file.code : "")).join("\n");
      const known = new Map<string, boolean>();
      const used = (name: string) => {
        if (!/^(\w+\\:)?-?rt-/.test(name)) return true;
        if (!known.has(name)) known.set(name, canMake(name, script));
        return known.get(name);
      };
      for (const file of files) {
        if (file.type !== "asset" || !file.fileName.endsWith(".css")) continue;
        const root = postcss.parse(file.source as string);
        root.walkRules((rule: Rule) => {
          const kept = rule.selectors.filter((selector) => canMatch(selector, used));
          if (!kept.length) rule.remove();
          else if (kept.length < rule.selectors.length) rule.selectors = kept;
        });
        root.walkAtRules((at) => {
          if (at.nodes && !at.nodes.length) at.remove();
        });
        file.source = root.toString();
      }
    },
  };
}
