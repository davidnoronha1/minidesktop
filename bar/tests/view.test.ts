import { expect, test } from "bun:test";
import { focusOrder } from "../src/screens";
import { View } from "../src/view";

const HALF = 936, FULL = 1888;

/** Columns 1, 2, … of these widths, with the ids given or the same numbers. */
const row = (focused: number | null, widths: number[], ids = widths.map((_, i) => i + 1)) =>
  widths.map((width, i) => ({ id: ids[i], width, workspace_id: 1, pos: [i + 1, 1] as [number, number], focused: ids[i] === focused }));
const four = (focused: number | null) => row(focused, [HALF, HALF, HALF, HALF]);
const start = () => new View(() => 1920);
const see = (view: View, windows: ReturnType<typeof row>) => [...view.follow(windows)].sort();

test("both halves are in view, also without a focus", () => {
  const view = start();
  expect(see(view, four(1))).toEqual([1, 2]);
  expect(see(view, four(2))).toEqual([1, 2]);
  expect(see(view, four(null))).toEqual([1, 2]);
});

test("focus moving by one column scrolls by one", () => {
  const view = start();
  see(view, four(2));
  expect(see(view, four(3))).toEqual([2, 3]);
  expect(see(view, four(2))).toEqual([2, 3]);
  expect(see(view, four(1))).toEqual([1, 2]);
});

test("a click on the bar brings its screen, though only its last focus is published", () => {
  const view = start();
  see(view, four(2));
  for (const id of focusOrder(four(2).slice(2), 3)) view.focus(four(2), id);
  expect(see(view, four(3))).toEqual([3, 4]);
});

test("a half next to a full-width window is alone until its neighbour is focused", () => {
  const view = start();
  const windows = (focused: number) => row(focused, [FULL, HALF, HALF]);
  expect(see(view, windows(1))).toEqual([1]);
  expect(see(view, windows(2))).toEqual([2]);
  expect(see(view, windows(3))).toEqual([2, 3]);
});

test("closing a new window scrolls back", () => {
  const view = start();
  see(view, row(2, [HALF, HALF]));
  expect(see(view, row(3, [HALF, HALF, HALF]))).toEqual([2, 3]);
  expect(see(view, row(2, [HALF, HALF]))).toEqual([1, 2]);
});

test("closing a window before the view leaves the view in place", () => {
  const view = start();
  see(view, four(3));
  expect(see(view, row(3, [HALF, HALF, HALF], [2, 3, 4]))).toEqual([3, 4]);
});

test("floating windows are in view", () => {
  const view = start();
  expect([...view.follow([{ id: 9, width: 400, workspace_id: 1, pos: null, focused: true }])]).toEqual([9]);
});
