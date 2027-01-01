import { expect, test } from "bun:test";
import type { AppInfo } from "../src/host";
import { modes } from "../src/modes";
import { matchMentionPrefix } from "../src/modes/mentions";
import { ai } from "../src/modes/ai";
import { searcher } from "../src/modes/apps";
import { bangs, parseBang } from "../src/modes/bangs";
import { parseClipboardPaths, parseFileUris } from "../src/modes/clipboard";
import { files, isFuzzyMatch, mapPathIndexesToCompactDir, rankFiles } from "../src/modes/files";
import { looksLikeMath } from "../src/modes/math";
import { calculate } from "../src/modes/mathjs";
import { formatTabSubtitle, tabs, tabSearcher } from "../src/modes/tabs";
import { web } from "../src/modes/web";
import { formatWindowSubtitle, windows, windowSearcher } from "../src/modes/windows";
import { route } from "../src/router";

const asked = (input: string) => route(input, modes).map((r) => r.mode.id);

test("who gets what", () => {
  expect(asked("")).toEqual(["windows", "tabs", "apps"]);
  expect(asked("fire")).toEqual(["files", "windows", "tabs", "apps", "actions", "web", "ai"]);
  expect(asked("2+2")).toEqual(["math", "windows", "tabs", "apps", "actions", "web", "ai"]);
  expect(asked("=pi")).toEqual(["math"]);
  expect(asked("!gh zig")).toEqual(["bangs"]);
  expect(asked("zig !gh")).toEqual(["bangs"]);
  expect(asked("! zig")).toEqual(["web"]);
  expect(asked("@s zig")).toEqual(["web"]);
  expect(asked("@s")).toEqual(["mentions"]);
  expect(asked("hello world!")).toEqual(["files", "windows", "tabs", "apps", "actions", "web", "ai"]);
  expect(asked("@")).toEqual(["mentions"]);
  expect(asked("@f")).toEqual(["mentions"]);
  expect(asked("@c")).toEqual(["clipboard"]);
  expect(asked("@c report")).toEqual(["clipboard"]);
  expect(asked("@w")).toEqual(["windows"]);
  expect(asked("@w report")).toEqual(["windows"]);
  expect(asked("@t")).toEqual(["tabs"]);
  expect(asked("@t github")).toEqual(["tabs"]);
  expect(asked("@ai")).toEqual(["mentions"]);
  expect(asked("@ai what is a monad")).toEqual(["ai"]);
  expect(asked("@f report")).toEqual(["files"]);
  expect(asked("PLAN.md")).toEqual(["files", "windows", "tabs", "apps", "actions", "web", "ai"]);
  expect(asked("~/Downloads")).toEqual(["files", "windows", "tabs", "apps", "actions", "web", "ai"]);
});

test("@ mentions list available prefixes and match valid tokens", () => {
  expect(matchMentionPrefix("@", modes)).toBeNull();
  expect(matchMentionPrefix("@nope ", modes)).toBeNull();
  expect(matchMentionPrefix("@f", modes)).toMatchObject({ token: "@f", active: false, mode: { id: "files" } });
  expect(matchMentionPrefix("@f router.ts", modes)).toMatchObject({ token: "@f", active: true, mode: { id: "files" } });
  expect(matchMentionPrefix("@w", modes)).toMatchObject({ token: "@w", active: true, mode: { id: "windows" } });
  expect(matchMentionPrefix("@w github", modes)).toMatchObject({ token: "@w", active: true, mode: { id: "windows" } });
  expect(matchMentionPrefix("@ai", modes)).toMatchObject({ token: "@ai", active: false, mode: { id: "ai" } });
  expect(matchMentionPrefix("@ai hi", modes)).toMatchObject({ token: "@ai", active: true, mode: { id: "ai" } });

  const mentionMode = modes.find((m) => m.id === "mentions")!;
  const all = mentionMode.results("", { host: {} as any, signal: new AbortController().signal, data: undefined }) as any[];
  expect(all.map((i) => i.subtitle)).toEqual(["@f", "@c", "@w", "@t", "@s", "@ai"]);
  expect(all[0].actions[0].run()).toEqual({ input: "@f " });

  const filtered = mentionMode.results("a", { host: {} as any, signal: new AbortController().signal, data: undefined }) as any[];
  expect(filtered.map((i) => i.subtitle)).toEqual(["@ai"]);

  const unknown = mentionMode.results("zzz", { host: {} as any, signal: new AbortController().signal, data: undefined }) as any[];
  expect(unknown[0].id).toBe("unknown");
});

test("files mode fuzzy-ranks matches and opens via files.open", async () => {
  expect(files.prefix).toBe("@f ");
  expect(files.claim?.("a")).toBeNull();
  expect(files.claim?.("2+2")).toBeNull();
  expect(files.claim?.("!gh zig")).toBeNull();
  expect(files.claim?.("my report")).toEqual({ query: "my report" });
  expect(files.claim?.("report-2024")).toEqual({ query: "report-2024" });
  expect(files.claim?.("docs")).toEqual({ query: "docs" });
  expect(files.claim?.("report.pdf")).toEqual({ query: "report.pdf" });
  expect(files.claim?.("song.flac")).toEqual({ query: "song.flac" });
  expect(files.claim?.("README.markdown")).toEqual({ query: "README.markdown" });
  expect(files.claim?.("deck.pptx")).toEqual({ query: "deck.pptx" });
  expect(files.claim?.("~/notes")).toEqual({ query: "~/notes" });

  // Plain text finds files and folders, by name only and if they match well.
  const mixed = [
    { path: "/home/u/Downloads", name: "Downloads", size: 0, mtimeMs: 0, kind: "directory", mime: "inode/directory", language: "" },
    { path: "/home/u/downloads.txt", name: "downloads.txt", size: 10, mtimeMs: 0, kind: "text", mime: "text/plain", language: "plaintext" },
  ];
  expect(rankFiles(mixed, "down", true).map((r) => r.file.name)).toEqual(["Downloads", "downloads.txt"]);
  expect(rankFiles(mixed, "home", true)).toEqual([]);
  expect(rankFiles(mixed, "down", false).map((r) => r.file.name)).toEqual(["Downloads", "downloads.txt"]);

  const sample = [
    { path: "/home/u/docs/quarterly_report.pdf", name: "quarterly_report.pdf", size: 10, mtimeMs: 0, kind: "pdf", mime: "application/pdf", language: "" },
    { path: "/home/u/notes/readme.txt", name: "readme.txt", size: 5, mtimeMs: 0, kind: "text", mime: "text/plain", language: "plaintext" },
  ];
  const ranked = rankFiles(sample, "qrep");
  expect(ranked.length).toBe(1);
  expect(ranked[0].file.name).toBe("quarterly_report.pdf");
  expect(ranked[0].nameIndexes.length).toBe(4);
  expect(ranked[0].nameIndexes).toEqual([0, 10, 11, 12]);

  // Exact or contiguous matches are NOT highlighted as fuzzy.
  expect(isFuzzyMatch("router.ts", "router.ts", [0, 1, 2, 3, 4, 5, 6, 7, 8])).toBe(false);
  expect(isFuzzyMatch("router.ts", "rout", [0, 1, 2, 3])).toBe(false);
  expect(isFuzzyMatch("router.ts", "rtrts", [0, 3, 5, 7, 8])).toBe(true);
  expect(mapPathIndexesToCompactDir("/home/u/docs/index.ts", "~/docs", [8, 9, 10, 11])).toEqual([2, 3, 4, 5]);
  expect(rankFiles(sample, "readme.txt")[0].nameIndexes).toEqual([]);

  const host = async () => ({ matches: sample });
  const items = await files.results("qrep", { host: host as any, signal: new AbortController().signal, data: undefined, prefixed: true });
  expect(items[0].meta?.kind).toBe("file");
  expect(items[0].meta?.fileKind).toBe("pdf");
  expect(items[0].actions[1]?.label).toBe("Copy path");
});

test("the model is asked about any text, and answers with one row", async () => {
  expect(ai.claim?.("   ")).toBeNull();
  expect(ai.claim?.("  what is a monad  ")).toEqual({ query: "what is a monad" });
  expect(ai.fallback).toBe(true);
  expect(ai.prefix).toBe("@ai ");

  const asked: string[] = [];
  const host = async (name: string, args: { prompt: string }) => { asked.push(`${name}:${args.prompt}`); };
  const [item] = (await ai.results("what is a monad", { host: host as any, signal: new AbortController().signal, data: undefined }));
  expect(item.title).toBe("Ask AI: “what is a monad”");
  expect(item.subtitle).toBe("Alt+↵ to open in md-chat");
  expect(item.score).toBe(0);
  await item.actions[0].run();
  expect(asked).toEqual(["chat.open:what is a monad"]);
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
  expect(parseBang("! zig")).toBeNull();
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
  expect(other.ids).toEqual(["brave"]);
  await other.run();
  expect(other.opened).toEqual(["https://search.brave.com/search?q=!imdb%20alien"]);
});

test("a bang being typed lists the ones it can become", () => {
  expect(bang("!g").ids).toEqual(["g", "gh", "gm", "gi"]);
  expect(bang("!wiki").ids).toEqual(["w", "brave"]);
  expect(bang("!g").run(1)).toEqual({ input: "!gh " });
  expect(bang("!").ids.length).toBeGreaterThan(5);
});

test("web search", async () => {
  const opened: string[] = [];
  const host = async (_: string, args: { url: string }) => { opened.push(args.url); };
  const [item] = (await web.results("a & b", { host: host as any, signal: new AbortController().signal, data: undefined }));
  await item.actions[0].run();
  expect(opened).toEqual(["https://search.brave.com/search?q=a%20%26%20b"]);
});

const app = (name: string, generic = "", keywords = "", uses = 0): AppInfo => ({ id: `${name}.desktop`, actionOf: "", name, generic, keywords, uses });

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

test("windows mode searches title, appId and workspace, and exposes focus/close", async () => {
  const winList = [
    { id: 1, title: "GitHub - minidesktop", appId: "chromium", workspace: "code", workspaceIdx: 1, focused: true },
    { id: 2, title: "zig build", appId: "foot", workspace: "2", workspaceIdx: 2, focused: false },
    { id: 3, title: "Notes.md", appId: "editor", workspace: "2", workspaceIdx: 2, focused: false },
  ];
  const search = windowSearcher(winList);
  expect(search("").map((r) => r.window.id)).toEqual([1, 2, 3]);
  expect(search("github").map((r) => r.window.id)).toEqual([1]);
  expect(search("chrom").map((r) => r.window.id)).toEqual([1]);
  expect(search("foot").map((r) => r.window.id)).toEqual([2]);
  expect(search("code").map((r) => r.window.id)).toEqual([1]);
  expect(search("zzz")).toEqual([]);

  expect(formatWindowSubtitle(winList[0])).toBe("chromium · code");
  expect(formatWindowSubtitle(winList[1])).toBe("foot · ws 2");

  const calls: string[] = [];
  const host = async (name: string, args: any) => {
    calls.push(`${name}:${JSON.stringify(args)}`);
    if (name === "windows.list") return { available: true, windows: winList };
    return null;
  };
  const data = await windows.load!(host as any);
  const items = windows.results("git", { host: host as any, signal: new AbortController().signal, data, prefixed: false }) as any[];
  expect(items.length).toBe(1);
  expect(items[0].title).toBe("GitHub - minidesktop");
  expect(items[0].subtitle).toBe("chromium · code");
  await items[0].actions[0].run();
  await items[0].actions[1].run();
  expect(calls).toEqual(["windows.list:{}", 'windows.focus:{"id":1}', 'windows.close:{"id":1}']);

  const unavailable = { available: false, search: windowSearcher([]) };
  expect(windows.results("", { host: host as any, signal: new AbortController().signal, data: unavailable, prefixed: false })).toEqual([]);
  expect((windows.results("", { host: host as any, signal: new AbortController().signal, data: unavailable, prefixed: true }) as any[])[0].id).toBe("status");
});

test("parseFileUris decodes local file URI lists and rejects non-URI text", () => {
  expect(parseFileUris("file:///home/david/My%20Videos/clip.mp4\r\n")).toEqual(["/home/david/My Videos/clip.mp4"]);
  expect(parseFileUris("# comment\nfile://localhost/tmp/a.png\nfile:///tmp/b.mp4\n")).toEqual(["/tmp/a.png", "/tmp/b.mp4"]);
  expect(parseFileUris("")).toBeNull();
  expect(parseFileUris("plain text")).toBeNull();
  expect(parseFileUris("see file:///tmp/a.mp4")).toBeNull();
  expect(parseFileUris("file://remote/share/a.mp4")).toBeNull();
  expect(parseFileUris("file:///bad%ZZ")).toBeNull();

  expect(parseClipboardPaths("/home/david/Pictures/map.png")).toEqual({ paths: ["/home/david/Pictures/map.png"], isUri: false });
  expect(parseClipboardPaths("file:///home/david/map.png\n")).toEqual({ paths: ["/home/david/map.png"], isUri: true });
  expect(parseClipboardPaths("/root-only")).toBeNull();
  expect(parseClipboardPaths("https://example.com/a.png")).toBeNull();
  expect(parseClipboardPaths("/a\n/b")).toBeNull();
  expect(parseClipboardPaths("see /home/david/map.png")).toBeNull();
});

test("tabs mode searches title and url, orders active/recent first, and sends focus/close", async () => {
  const tabList = [
    { id: 10, windowId: 1, title: "Docs", url: "https://www.ziglang.org/documentation/master/", favIconUrl: "", active: false, pinned: false, lastAccessed: 100 },
    { id: 20, windowId: 2, title: "Pull Requests", url: "https://github.com/example/repo/pulls", favIconUrl: "", active: true, pinned: false, lastAccessed: 50 },
    { id: 30, windowId: 1, title: "Settings", url: "chrome://settings", favIconUrl: "", active: false, pinned: false, lastAccessed: 200 },
  ];
  expect(formatTabSubtitle(tabList[0])).toBe("ziglang.org");
  expect(formatTabSubtitle(tabList[2])).toBe("chrome");

  const search = tabSearcher(tabList);
  expect(search("").map((r) => r.tab.id)).toEqual([20, 30, 10]);
  expect(search("zig").map((r) => r.tab.id)).toEqual([10]);
  expect(search("pulls").map((r) => r.tab.id)).toEqual([20]);
  expect(search("zzz")).toEqual([]);

  const calls: string[] = [];
  const host = async (name: string, args: any) => {
    calls.push(`${name}:${JSON.stringify(args)}`);
    if (name === "tabs.list") {
      return {
        available: true,
        connected: true,
        tabs: tabList,
        favicons: { "https://www.ziglang.org": "data:image/png;base64,iVBORw0KGgo=" },
      };
    }
    return null;
  };
  const data = await tabs.load!(host as any);
  const items = tabs.results("zig", { host: host as any, signal: new AbortController().signal, data, prefixed: false }) as any[];
  expect(items.length).toBe(1);
  expect(items[0].title).toBe("Docs");
  expect(items[0].subtitle).toBe("ziglang.org");
  expect(items[0].icon?.props?.src).toBe("data:image/png;base64,iVBORw0KGgo=");
  await items[0].actions[0].run();
  await items[0].actions[1].run();
  expect(calls).toEqual([
    "tabs.list:{}",
    'tabs.focus:{"id":10,"windowId":1}',
    'tabs.close:{"id":10}',
  ]);

  const unavailable = { available: false, connected: false, activeByWindow: new Map(), favicons: {}, search: tabSearcher([]) };
  expect(tabs.results("", { host: host as any, signal: new AbortController().signal, data: unavailable, prefixed: false })).toEqual([]);
  expect((tabs.results("", { host: host as any, signal: new AbortController().signal, data: unavailable, prefixed: true }) as any[])[0].id).toBe("status");
  const disconnected = { available: true, connected: false, activeByWindow: new Map(), favicons: {}, search: tabSearcher([]) };
  expect(tabs.results("", { host: host as any, signal: new AbortController().signal, data: disconnected, prefixed: false })).toEqual([]);
  expect((tabs.results("", { host: host as any, signal: new AbortController().signal, data: disconnected, prefixed: true }) as any[])[0].id).toBe("status");
});
