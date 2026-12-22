The lead ran your work: `zig build` ok, 153/153 unit tests, all four cross-builds ok, stub script 12/12. The live script FAILS on the PWA launch, because of the pre-existing add_script bug noted in docs/daemon.md. Fix that bug now, in the same worktree; widgets depend on it. The sandbox rules still apply (never BypassSandbox).

Root cause, verified against Chromium 159:
- PWA.launch returns the id of a target of type "tab", not "page". (Target.getTargets with filter [{}] shows both.) A session attached to it has no Page domain, hence "'Page.addScriptToEvaluateOnNewDocument' wasn't found".
- On that tab session, Target.setAutoAttach {autoAttach:true, waitForDebuggerOnStart:false, flatten:true} emits Target.attachedToTarget with targetInfo.type "page" and a new sessionId, BEFORE the reply to setAutoAttach. Page.addScriptToEvaluateOnNewDocument succeeds on that page session.

Do:
1. Add the needed launch stage(s) for the PWA path. Match the event to the launch by its parent sessionId, ignore non-page children, and don't rely on the event/reply order: handle either arriving first, within the existing deadline. createTarget windows keep their current path.
2. Use the PAGE target id and page session for everything stored and returned (targets, target_to_slug, reuse, closing, targetId in the reply). Target discovery doesn't report "tab" targets by default, so tracking the tab id would mean window close, app unload and idle exit never fire. Check that code and say what you found. Also handle detach/destroy events so one closed window isn't counted twice.
3. Make the stub browser behave like the real one: PWA.launch returns a tab target, Page.* on the tab session returns error -32601, setAutoAttach emits the event. Without your fix the stub PWA test must fail.
4. Extend the live script: after the PWA launch, close the window over CDP or by a control command and assert that `daemon list` no longer shows the window; and that a second launch works.
5. The app's preload shim must still be injected before the app's own scripts run (the current path reloads after adding the script). Assert it in the stub.
6. Update the note in docs/daemon.md: the bug is fixed.
Report in the same format as before.
