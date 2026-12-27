# Taste
- Wants all aesthetics (styles, shared components) to live in the shared `ui/` package so each application's own code is purely functionality and layout, making the look easy to change in one place. Confidence: 0.8
- Prefers maximal sharing across apps: one shared set of controls, styles and components instead of multiple per-app duplicates. Confidence: 0.8
- Install/runtime state belongs in one external location, not in the repo. Confidence: 0.7
- In UI status displays, prefers indicators to be additive: a new state (e.g. plugged in) should be shown alongside the existing indicator (battery level), not swap in and hide it. Confidence: 0.6
- Once the design is settled, wants the assistant to wrap up and deliver the finished result (plan written out, work finished) rather than continuing to explore or ask further clarifying questions — twice interrupted exploration with Esc and said "please finish". Confidence: 0.6
- Treats slow compile/build times as a defect worth fixing, not a given — repeatedly pushes back when any app's build is slow ("bar compile times are still really slow", later "md-bar is still kind of slow to build"), expecting low build latency for every app and every build path (dev, production, reload). Confidence: 0.8
- Expects a uniform per-app dev loop: every app in the repo should support the same `make -C <app> reload` workflow, and reports it as broken when an app lacks one ("make -C lock reload doesnt work"). Confidence: 0.65
