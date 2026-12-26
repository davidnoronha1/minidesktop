// Every mode. The order decides between two that claim the same text exclusively, and between equal scores.

import type { AnyMode } from "../mode";
import { ai } from "./ai";
import { apps } from "./apps";
import { bangs } from "./bangs";
import { files } from "./files";
import { math } from "./math";
import { web } from "./web";

export const modes: AnyMode[] = [bangs, math, files, apps, ai, web];
