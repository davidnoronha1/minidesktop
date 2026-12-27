// Asks the configured model whatever is in the box, when nothing else found a real match.

import { modeIcons } from "../../../ui/launch/ModeIcons";
import { defineMode, score } from "../mode";

let activeModel = "AI";

export function setAiModel(model: string) {
  if (model.trim()) activeModel = model.trim();
}

export function getAiModel(): string {
  return activeModel;
}

export const ai = defineMode({
  id: "ai",
  name: "Ask the model",
  icon: modeIcons.ai,
  prefix: "@ai ",
  fallback: true,
  needs: ["chat.open"],
  claim: (input) => (input.trim() ? { query: input.trim() } : null),
  results: (query, { host }) => query ? [
    {
      id: "ask",
      title: `Ask ${activeModel}: “${query}”`,
      subtitle: "Alt+↵ to open in md-chat",
      score: score.fallback,
      actions: [{ label: "Copy", run: () => host("chat.open", { prompt: query }) }],
    },
  ] : [],
});
