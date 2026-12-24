import { evaluate, format } from "mathjs";

/** Null if it isn't math, or not finished yet. */
export function calculate(expression: string): string | null {
  try {
    const value = evaluate(expression);
    if (value === undefined || value === null || typeof value === "function") return null;
    // Hides the last digits, where 0.1 + 0.2 goes wrong.
    return format(value, { precision: 12 });
  } catch {
    return null;
  }
}
