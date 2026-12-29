// Every mode. The order decides between two that claim the same text exclusively, and between equal scores.

import type { AnyMode } from "../mode";
import { actions } from "./actions";
import { ai } from "./ai";
import { apps } from "./apps";
import { bangs } from "./bangs";
import { clipboard } from "./clipboard";
import { files } from "./files";
import { math } from "./math";
import { createMentionsMode } from "./mentions";
import { tabs } from "./tabs";
import { web } from "./web";
import { windows } from "./windows";

const coreModes: AnyMode[] = [bangs, math, files, clipboard, windows, tabs, apps, actions, web, ai];
export const mentions = createMentionsMode(coreModes);
export const modes: AnyMode[] = [mentions, ...coreModes];
