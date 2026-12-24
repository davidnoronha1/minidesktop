import { expect, test } from "bun:test";
import type { AppInfo } from "../src/ui/host";
import { modes } from "../src/ui/modes";
import { searcher } from "../src/ui/modes/apps";
import { bangs, parseBang } from "../src/ui/modes/bangs";
import { looksLikeMath } from "../src/ui/modes/math";
import { calculate } from "../src/ui/modes/mathjs";
import { web } from "../src/ui/modes/web";
import { route } from "../src/ui/router";

const asked = (input: string) => route(input, modes).map((r) => r.mode.id);

test("who gets what", () => {
  expect(asked("")).toEqual(["apps"]);
  expect(asked("fire")).toEqual(["apps", "web"]);
  expect(asked("2+2")).toEqual(["math", "apps", "web"]);
  expect(asked("=pi")).toEqual(["math"]);
  expect(asked("!gh zig")).toEqual(["bangs"]);
  expect(asked("zig !gh")).toEqual(["bangs"]);
  expect(asked("hello world!")).toEqual(["apps", "web"]);
});

test("math", () => {
  expect(calculate("2+2")).toBe("4");
  expect(calculate("0.1+0.2")).toBe("0.3");
  expect(calculate("(3 + 4)^2 / 7")).toBe("7");
  expect(calculate("100 + 10%")).toBe("110");
  expect(calculate("5 km to m")).toBe("5000 m");
  for (const text of ["2+", "", "sqrt", "7-zip"]) expect(calculate(text)).toBeNull();
  for (const text of ["2+2", "sqrt(2)", "5 km to miles", "50%"]) expect(looksLikeMath(text)).toBe(true);
  for (const text of ["firefox", "2048", "c++"]) expect(looksLikeMath(text)).toBe(false);
});

test("parseBang", () => {
  expect(parseBang("!gh")).toEqual({ word: "gh", query: "", finished: false });
  expect(parseBang("!gh ")).toEqual({ word: "gh", query: "", finished: true });
  expect(parseBang("!GH zig build")).toEqual({ word: "gh", query: "zig build", finished: true });
  expect(parseBang("zig build !gh")).toEqual({ word: "gh", query: "zig build", finished: false });
  expect(parseBang("really!")).toBeNull();
  expect(parseBang("a !b c")).toBeNull();
});

function bang(input: string) {
  const opened: string[] = [];
  const host = async (_: string, args: { url: string }) => { opened.push(args.url); };
  const items = bangs.results(input, { host: host as any, signal: new AbortController().signal, data: undefined }) as any[];
  return { items, ids: items.map((i) => i.id), run: (i = 0) => items[i].actions[0].run(), opened };
}

test("bangs open the site's search", async () => {
  const known = bang("!gh c++ & zig $&");
  expect(known.ids).toEqual(["gh"]);
  await known.run();
  expect(known.opened).toEqual(["https://github.com/search?q=c%2B%2B%20%26%20zig%20%24%26"]);

  const front = bang("!yt ");
  await front.run();
  expect(front.opened).toEqual(["https://www.youtube.com"]);

  const other = bang("!imdb alien");
  expect(other.ids).toEqual(["duckduckgo"]);
  await other.run();
  expect(other.opened).toEqual(["https://duckduckgo.com/?q=!imdb%20alien"]);
});

test("a bang being typed lists the ones it can become", () => {
  expect(bang("!g").ids).toEqual(["g", "gh", "gm", "gi"]);
  expect(bang("!wiki").ids).toEqual(["w", "duckduckgo"]);
  expect(bang("!g").run(1)).toEqual({ input: "!gh " });
  expect(bang("!").ids.length).toBeGreaterThan(5);
});

test("web search", async () => {
  const opened: string[] = [];
  const host = async (_: string, args: { url: string }) => { opened.push(args.url); };
  const [item] = (await web.results("a & b", { host: host as any, signal: new AbortController().signal, data: undefined }));
  await item.actions[0].run();
  expect(opened).toEqual(["https://duckduckgo.com/?q=a%20%26%20b"]);
});

const app = (name: string, generic = "", keywords = "", uses = 0): AppInfo => ({ id: `${name}.desktop`, name, generic, keywords, uses });

test("applications", () => {
  const list = [
    app("Foot", "Terminal", "shell;prompt;"),
    app("Chromium", "Web Browser", "", 9),
    app("Thunar", "File Manager", "", 2),
    app("Font Viewer", "", "", 0),
  ];
  const search = searcher(list);
  const names = (query: string) => search(query).map((found) => found.app.name);
  expect(names("")).toEqual(["Chromium", "Thunar", "Font Viewer", "Foot"]);
  expect(names("chrom")[0]).toBe("Chromium");
  expect(names("foot")[0]).toBe("Foot");
  expect(names("terminal")).toContain("Foot");
  expect(names("shell")).toContain("Foot");
  expect(names("fi")).toContain("Thunar");
  expect(names("zzz")).toEqual([]);
  expect(names("chrom").length).toBe(1);
});
