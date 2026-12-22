# Task: leftover aerogel problems (only /home/david/Projects/aerogel, branch file-capability)
Section 9 of minidesktop/.agents/followups.md lists them (the source file AEROGEL_NOTES.md is now
in git history: `git log --all -- pdf/AEROGEL_NOTES.md` in minidesktop). Re-check each against
the current code first; some are fixed already. Each fix needs a test. `findInstalledAppId` was
changed in f477074, so check before touching it. Also: stop the "Google API keys are missing"
banner in browsers aerogel spawns (research how for Chromium 159; show evidence), and fix the
pre-existing abort in the platform/shortcuts.zig test when the test binary runs directly.
A branch `browser-hooks` (someone else's) changes launch and daemon code: keep your edits there
small and local. Run zig build test and the four cross-builds.
