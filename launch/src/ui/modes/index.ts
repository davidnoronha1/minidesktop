// Every mode. The order decides between two that claim the same text exclusively, and between equal scores.

import type { AnyMode } from "../mode";
import { apps } from "./apps";
import { bangs } from "./bangs";
import { math } from "./math";
import { web } from "./web";

export const modes: AnyMode[] = [bangs, math, apps, web];
