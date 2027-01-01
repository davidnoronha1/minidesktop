import { expect, test } from "bun:test";
import { focusOrder, screens } from "../src/screens";

const tile = (id: number, column: number | null, width: number, workspace_id = 1, row = 1) => ({
  id, width, workspace_id, pos: column === null ? null : ([column, row] as [number, number]),
});
const ids = (windows: ReturnType<typeof tile>[]) => screens(windows, 1920).map((s) => s.map((w) => w.id));

test("halves pair up and a full-width window is alone", () => {
  expect(ids([tile(1, 1, 936), tile(2, 2, 936), tile(3, 3, 936), tile(4, 4, 1888), tile(5, 5, 936)]))
    .toEqual([[1, 2], [3], [4], [5]]);
});

test("thirds fit three to a screen", () => {
  expect(ids([1, 2, 3, 4].map((n) => tile(n, n, 619)))).toEqual([[1, 2, 3], [4]]);
});

test("windows stacked in a column take its width once", () => {
  expect(ids([tile(1, 1, 936), tile(2, 1, 936, 1, 2), tile(3, 2, 936), tile(4, 3, 936)])).toEqual([[1, 2, 3], [4]]);
});

test("workspaces and floating windows are not joined", () => {
  expect(ids([tile(1, 1, 936), tile(2, 1, 936, 2), tile(3, null, 400, 2), tile(4, null, 400, 2)]))
    .toEqual([[1], [2], [3], [4]]);
});

test("focus goes over the screen's ends and stops at the window", () => {
  const [a, b, c] = [tile(1, 1, 619), tile(2, 2, 619), tile(3, 3, 619)];
  expect(focusOrder([a, b, c], 2)).toEqual([1, 3, 2]);
  expect(focusOrder([a, b], 1)).toEqual([2, 1]);
  expect(focusOrder([a], 1)).toEqual([1]);
});
