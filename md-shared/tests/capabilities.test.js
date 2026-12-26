import { expect, test } from "bun:test";
import { grantScope, writeGrantBytes } from "../ui/files";
import { pickFolder } from "../ui/capabilities";
import { follow } from "../ui/signals";

test("dispose revokes owned and late preview tokens exactly once", () => {
  const calls = [];
  const scope = grantScope(async (name, args) => calls.push([name, args.token]));
  scope.keep("one");
  scope.keep("two");
  scope.release("one");
  scope.dispose();
  scope.dispose();
  expect(scope.keep("late")).toBe(false);
  expect(calls).toEqual(["one", "two", "late"].map(t => ["fs_revoke", t]));
});

test("write conflict preserves the original ETag until an explicit overwrite", async () => {
  const original = globalThis.fetch;
  const calls = [];
  globalThis.fetch = async (_, options) => {
    calls.push(options.headers);
    return calls.length === 1 ? new Response(null, { status: 412 }) : Response.json({ etag: "new", size: 3 });
  };
  try {
    const grant = { token: "file", etag: "old", write: true };
    expect(await writeGrantBytes(grant, "abc")).toBe(false);
    expect(grant.etag).toBe("old");
    expect(await writeGrantBytes(grant, "abc", true)).toBe(true);
    expect(grant.etag).toBe("new");
    grant.write = false;
    await expect(writeGrantBytes(grant, "abc", true)).rejects.toThrow("Read-only");
    expect(calls).toEqual([{ "If-Match": "old" }, { "X-Aerogel-Force": "1" }]);
  } finally {
    globalThis.fetch = original;
  }
});

test("picker filters unrelated replies, removes listeners and handles cancellation", async () => {
  const original = globalThis.aerogel;
  const callbacks = new Set();
  globalThis.aerogel = {
    ready: Promise.resolve(),
    onMessage(_, cb) { callbacks.add(cb); return () => callbacks.delete(cb); },
    async call(_, { id }) {
      for (const cb of callbacks) {
        cb({ id: id + 1, path: "/wrong" });
        cb({ id, path: null });
      }
    },
  };
  try {
    expect(await pickFolder()).toBeNull();
    expect(callbacks.size).toBe(0);
    globalThis.aerogel.call = async () => { throw new Error("denied"); };
    await expect(pickFolder()).rejects.toThrow("denied");
    expect(callbacks.size).toBe(0);
  } finally {
    globalThis.aerogel = original;
  }
});

test("channel signal owns a closeable subscription", () => {
  const original = globalThis.aerogel;
  let channel, closed = false;
  globalThis.aerogel = { Channel: class {
    constructor() { channel = this; }
    close() { closed = true; }
  }};
  try {
    const value = follow("sysinfo.power");
    expect(value.value).toBeUndefined();
    channel.onmessage({ data: 82 });
    expect(value.value).toBe(82);
    value.close();
    expect(closed).toBe(true);
  } finally {
    globalThis.aerogel = original;
  }
});
