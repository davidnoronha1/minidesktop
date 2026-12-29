// md-dialog's page: one component per dialog mode.

import { DesktopTheme } from "../DesktopTheme";
import { TitleBar } from "@aerogel/ui";
import { signal } from "@aerogel/ui/signals";
import { Button } from "@radix-ui/themes";
import { render } from "preact";
import { cancel, connect, spec } from "../../dialog/src/app";
import { Frame, Label } from "./Frame";
import { AreaSelection } from "./modes/AreaSelection";
import { Entry } from "./modes/Entry";
import { FileSelection } from "./modes/FileSelection";
import { Forms } from "./modes/Forms";
import { Message } from "./modes/Message";
import { Progress } from "./modes/Progress";
import "./page.css";

const modes: Record<string, any> = {
  info: Message,
  warning: Message,
  err: Message,
  question: Message,
  entry: Entry,
  password: Entry,
  progress: Progress,
  forms: Forms,
  file_selection: FileSelection,
  area_selection: AreaSelection,
};

const error = signal("");

function Content() {
  if (error.value) {
    return (
      <Frame buttons={<Button type="button" onClick={cancel}>Close</Button>}>
        <Label>md-dialog error: {error.value}</Label>
      </Frame>
    );
  }
  const Mode = modes[spec.value?.mode];
  return Mode ? <Mode spec={spec.value} /> : null;
}

function App() {
  return (
    <DesktopTheme layout="column">
      {spec.value?.mode !== "area_selection" && <TitleBar title={spec.value?.title || "md-dialog"} onClose={cancel} />}
      <Content />
    </DesktopTheme>
  );
}

window.addEventListener("keydown", (e) => {
  if (e.defaultPrevented) return;
  if (e.key === "Escape") {
    e.preventDefault();
    cancel();
  } else if (e.key === "Enter" && !(e.target as Element).closest("button, [role=listbox]")) {
    e.preventDefault();
    document.querySelector<HTMLButtonElement>("form button:not([type=button])")?.click();
  }
});

render(<App />, document.getElementById("app")!);
connect().catch((e) => {
  error.value = e.message;
});
