import { expect, test } from "bun:test";
import hljs from "../../ui/launch/preview/hljs";
import { resolveLocalImagePath } from "../../ui/launch/preview/markdownPaths";

test("registers zig and zon syntax highlighting", () => {
  expect(hljs.getLanguage("zig")).toBeTruthy();
  expect(hljs.getLanguage("zon")).toBeTruthy();
  const out = hljs.highlight('const x: u32 = @intCast(42);\npub fn greet() void {}\n// hi', { language: "zig" }).value;
  expect(out).toContain("hljs-keyword");
  expect(out).toContain("hljs-built_in");
  expect(out).toContain("hljs-type");
  expect(out).toContain("hljs-number");
  expect(out).toContain("hljs-comment");
  expect(out).toContain("hljs-title function_");
});

test("resolves local markdown image paths relative to the document", () => {
  const base = "/home/david/notes/project/README.md";
  expect(resolveLocalImagePath("./shot.png", base)).toBe("/home/david/notes/project/shot.png");
  expect(resolveLocalImagePath("assets/diagram.svg", base)).toBe("/home/david/notes/project/assets/diagram.svg");
  expect(resolveLocalImagePath("../shared/my%20pic.webp", base)).toBe("/home/david/notes/shared/my pic.webp");
  expect(resolveLocalImagePath("pic.jpg?v=2#dark", base)).toBe("/home/david/notes/project/pic.jpg");
  expect(resolveLocalImagePath("~/Pictures/cat.png", base)).toBe("/home/david/Pictures/cat.png");
  expect(resolveLocalImagePath("/home/david/Downloads/a.png", base)).toBe("/home/david/Downloads/a.png");
  expect(resolveLocalImagePath("file:///home/david/Downloads/b%20c.png", base)).toBe("/home/david/Downloads/b c.png");
});

test("ignores remote, inline, and non-file schemes", () => {
  const base = "/home/david/notes/README.md";
  expect(resolveLocalImagePath("https://example.com/a.png", base)).toBeNull();
  expect(resolveLocalImagePath("http://example.com/a.png", base)).toBeNull();
  expect(resolveLocalImagePath("data:image/png;base64,AAA", base)).toBeNull();
  expect(resolveLocalImagePath("blob:http://localhost/123", base)).toBeNull();
  expect(resolveLocalImagePath("javascript:alert(1)", base)).toBeNull();
  expect(resolveLocalImagePath("", base)).toBeNull();
});
