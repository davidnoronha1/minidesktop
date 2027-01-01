import { afterEach, expect, spyOn, test } from "bun:test";
import type { Host } from "../src/host";
import { type AnyMode, type Item, matched, score } from "../src/mode";
import { createRouter, route, type Row } from "../src/router";

const item = (id: string, at: number = score.fallback): Item => ({ id, title: id, score: at, actions: [{ label: "Go", run() {} }] });
const mode = (id: string, rest: Partial<AnyMode> = {}): AnyMode => ({ id, name: id, icon: null, results: () => [item("x")], ...rest });
const noHost: Host = () => Promise.reject(new Error("no host"));
const tick = () => new Promise((resolve) => setTimeout(resolve));

function start(modes: AnyMode[], host = noHost) {
  const shown: string[][] = [];
  const router = createRouter(modes, host, (rows: Row[]) => shown.push(rows.map((row) => row.key)));
  return { ...router, shown, last: () => shown.at(-1) };
}

let errors: ReturnType<typeof spyOn> | undefined;
afterEach(() => errors?.mockRestore());

test("a prefix goes to its mode alone, without the prefix", () => {
  const modes = [mode("all"), mode("sum", { prefix: "=" })];
  expect(route("= 2+2", modes)).toEqual([{ mode: modes[1], query: "2+2" }]);
  expect(route("2+2", modes)).toEqual([{ mode: modes[0], query: "2+2" }]);
});

test("claims choose the modes, and the first exclusive one wins", () => {
  const modes = [
    mode("all"),
    mode("never", { claim: () => null }),
    mode("bang", { claim: (input) => (input.startsWith("!") ? { query: input.slice(1), exclusive: true } : null) }),
    mode("late", { claim: () => ({ query: "changed" }) }),
  ];
  expect(route("hi", modes).map((r) => [r.mode.id, r.query])).toEqual([["all", "hi"], ["late", "changed"]]);
  expect(route("!hi", modes).map((r) => [r.mode.id, r.query])).toEqual([["bang", "hi"]]);
});

test("real matches go by their mode's rank, weak ones by score", () => {
  const { search, last } = start([
    mode("files", { rank: 4, results: () => [item("file", score.match(1))] }),
    mode("apps", { results: () => [item("app", score.match(0.9))] }),
    mode("windows", { rank: 2, results: () => [item("window", score.match(0.8)), item("weak", score.match(0.2))] }),
    mode("actions", { rank: 1, results: () => [item("action", score.match(0.6))] }),
    mode("math", { results: () => [item("sum", score.answer)] }),
  ]);
  search("x");
  expect(last()).toEqual(["math:sum", "actions:action", "windows:window", "apps:app", "files:file", "windows:weak"]);
});

test("items are shown at once, best first, with equal ones in order", () => {
  const { search, shown } = start([
    mode("web"),
    mode("apps", { results: () => [item("bad", score.match(0.1)), item("good", score.match(0.9)), item("same", score.match(0.9))] }),
    mode("math", { results: () => [item("answer", score.answer)] }),
  ]);
  search("a");
  expect(shown).toEqual([["math:answer", "apps:good", "apps:same", "apps:bad", "web:x"]]);
});

test("late results join, and those for old text are dropped", async () => {
  const waiting: Record<string, (items: Item[]) => void> = {};
  const signals: AbortSignal[] = [];
  const slow = mode("slow", {
    results: (query, { signal }) => {
      signals.push(signal);
      return new Promise((resolve) => { waiting[query] = resolve; });
    },
  });
  const { search, shown, last } = start([mode("web"), slow]);
  search("a");
  search("ab");
  expect(signals.map((s) => s.aborted)).toEqual([true, false]);
  waiting.a([item("old")]);
  await tick();
  expect(shown).toEqual([["web:x"], ["web:x"]]);
  waiting.ab([item("new", score.answer)]);
  await tick();
  expect(last()).toEqual(["slow:new", "web:x"]);
});

test("a mode that fails leaves the others alone", async () => {
  errors = spyOn(console, "error").mockImplementation(() => {});
  const { search, last } = start([
    mode("throws", { results: () => { throw new Error("no"); } }),
    mode("rejects", { results: () => Promise.reject(new Error("no")) }),
    mode("unloadable", { load: () => Promise.reject(new Error("no")) }),
    mode("web"),
  ]);
  search("a");
  await tick();
  expect(last()).toEqual(["web:x"]);
  expect(errors).toHaveBeenCalledTimes(3);
});

test("load runs once, and its data is there before results", async () => {
  let loads = 0;
  const lazy = mode("lazy", { load: async () => ++loads, results: (_, { data }) => [item(`data${data}`)] });
  const { search, ready, shown, last } = start([lazy]);
  search("a");
  expect(last()).toEqual([]);
  await ready();
  expect(last()).toEqual(["lazy:data1"]);
  search("b");
  expect(shown.length).toBe(3); // Now at once.
  expect(last()).toEqual(["lazy:data1"]);
  expect(loads).toBe(1);
});

test("a mode can call only the host functions it needs", async () => {
  const called: string[] = [];
  const host = (async (name: string) => { called.push(name); return []; }) as unknown as Host;
  let refused = "";
  const greedy = mode("greedy", {
    needs: ["apps.list"],
    results: async (_, { host }) => {
      await host("apps.list");
      await host("open.url", { url: "https://example.com" }).catch((e: Error) => { refused = e.message; });
      return [];
    },
  });
  start([greedy], host).search("a");
  await tick();
  expect(called).toEqual(["apps.list"]);
  expect(refused).toContain("open.url");
});

const ask = mode("ai", { fallback: true });

test("a fallback mode stays hidden while another mode has a real match", () => {
  const { search, last } = start([mode("apps", { results: () => [item("found", score.match(0.9))] }), ask]);
  search("a");
  expect(last()).toEqual(["apps:found"]);
});

test("a fallback mode shows when no other mode reaches a real match", () => {
  const { search, last } = start([mode("apps", { results: () => [item("weak", score.match(0.1))] }), ask]);
  search("a");
  expect(last()).toEqual(["apps:weak", "ai:x"]);

  const none = start([mode("apps", { results: () => [] }), ask]);
  none.search("a");
  expect(none.last()).toEqual(["ai:x"]);
});

test("a match at exactly the threshold counts as a real match", () => {
  expect(matched).toBe(1.5);
  const { search, last } = start([mode("apps", { results: () => [item("edge", 1.5), item("under", 1.49)] }), ask]);
  search("a");
  expect(last()).toEqual(["apps:edge", "apps:under"]);
});

test("a fallback mode's own prefix shows it, whatever another mode would have found", () => {
  const ai = mode("ai", {
    prefix: "@ai ",
    fallback: true,
    claim: (input) => (input.trim() ? { query: input.trim() } : null),
    results: (query) => [item(query)],
  });
  const { search, last } = start([mode("apps", { results: () => [item("found", score.match(1))] }), ai]);
  search("@ai what is a monad");
  expect(last()).toEqual(["ai:what is a monad"]);
  search("what is a monad");
  expect(last()).toEqual(["apps:found"]);
});

test("a late match takes the fallback rows away again", async () => {
  const waiting: Record<string, (items: Item[]) => void> = {};
  const slow = mode("slow", {
    results: (query) => new Promise((resolve) => { waiting[query] = resolve; }),
  });
  const { search, last } = start([slow, ask]);
  search("a");
  expect(last()).toEqual(["ai:x"]);
  waiting.a([item("late", score.match(0.9))]);
  await tick();
  expect(last()).toEqual(["slow:late"]);

  search("b");
  expect(last()).toEqual(["ai:x"]);
  waiting.b([item("weak", score.match(0.1))]);
  await tick();
  expect(last()).toEqual(["slow:weak", "ai:x"]);
});

