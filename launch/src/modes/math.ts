import { copyOrThrow } from "../../../md-shared/ui/clipboard";
// A calculator: `2+2`, `sqrt(2)`, `5 km to miles`, or anything after `=`.

import { modeIcons } from "../../../ui/launch/ModeIcons";
import { defineMode, score } from "../mode";

/** Whether to try it as math without a `=`: a number, and something to do with it. */
export const looksLikeMath = (input: string) => /\d/.test(input) && /[-+*/^%!(]|\s(to|in)\s/.test(input);

export const math = defineMode({
  id: "math",
  name: "Calculator",
  icon: modeIcons.math,
  prefix: "=",
  claim: (input) => (looksLikeMath(input) ? { query: input } : null),
  // Large, so it is a file of its own, read when something first looks like math.
  load: () => import("./mathjs"),
  results(query, { data }) {
    const answer = data.calculate(query);
    if (answer === null) return [];
    return [
      {
        id: "answer",
        title: answer,
        subtitle: query,
        score: score.answer,
        actions: [
          { label: "Copy", run: () => copyOrThrow(answer) },
          { label: "Continue with this", run: () => ({ input: answer }) },
        ],
      },
    ];
  },
});
