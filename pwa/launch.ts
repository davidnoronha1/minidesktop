// An installed file handler and its plain Chromium window share an origin.
// Only a fresh, untouched ?receive window volunteers for exactly one batch.
type OpenFiles = (files: FileSystemFileHandle[]) => void | Promise<void>;
const offers = "md-viewer-launch";

function waitForFiles(open: OpenFiles) {
  const channel = new BroadcastChannel(offers);
  const inbox = new BroadcastChannel(crypto.randomUUID());
  const events = new AbortController();
  const timeout = setTimeout(cancel, 45000);
  function cancel() {
    clearTimeout(timeout);
    channel.close();
    inbox.close();
    events.abort();
  }
  for (const event of ["pointerdown", "keydown", "drop", "pagehide"]) {
    window.addEventListener(event, cancel, { capture: true, signal: events.signal });
  }
  channel.onmessage = ({ data }) => {
    if (data.offer) channel.postMessage({ offerId: data.offer, inbox: inbox.name });
  };
  inbox.onmessage = async ({ data }) => {
    const files: FileSystemFileHandle[] = data.files;
    if (!files?.length) return;
    // Check access in this window before retiring the file handler. If a
    // grant did not follow the handle, keep the original permission context.
    const readable = await Promise.all(files.map(file =>
      (file as any).queryPermission({ mode: "read" }).catch(() => "denied")
    ));
    if (events.signal.aborted) return;
    if (readable.some(permission => permission !== "granted")) {
      inbox.postMessage({ declined: data.offer });
      cancel();
      window.close();
      return;
    }
    inbox.postMessage({ received: data.offer });
    cancel();
    await open(files);
  };
}

// Serialize offers, not the lifetime of the windows. Send the handles only
// to the first responding viewer, and keep the PWA if it doesn't acknowledge.
function offerFiles(files: FileSystemFileHandle[]) {
  return new Promise<boolean>((resolve) => {
    const channel = new BroadcastChannel(offers);
    const offer = crypto.randomUUID();
    let inbox: BroadcastChannel | undefined;
    const repeat = setInterval(() => channel.postMessage({ offer }), 150);
    const timeout = setTimeout(() => finish(false), 3000);
    function finish(received: boolean) {
      clearTimeout(timeout);
      clearInterval(repeat);
      channel.close();
      inbox?.close();
      resolve(received);
    }
    channel.onmessage = ({ data }) => {
      if (data.offerId !== offer || inbox) return;
      clearInterval(repeat);
      inbox = new BroadcastChannel(data.inbox);
      inbox.onmessage = ({ data }) => {
        if (data.received === offer) finish(true);
        else if (data.declined === offer) finish(false);
      };
      inbox.postMessage({ offer, files });
    };
    channel.postMessage({ offer });
  });
}

export function handleLaunch(open: OpenFiles, empty?: () => void) {
  const url = new URL(location.href);
  if (url.pathname !== "/" && url.searchParams.has("receive")) {
    url.searchParams.delete("receive");
    history.replaceState(history.state, "", url);
    waitForFiles(open);
  }
  (window as any).launchQueue?.setConsumer(async ({ files }: { files: FileSystemFileHandle[] }) => {
    if (!files?.length) return empty?.();
    if (navigator.serviceWorker.controller && navigator.locks && location.pathname === "/") {
      const sent = await navigator.locks.request(offers, () => offerFiles(files)).catch(() => false);
      if (sent) return window.close();
    }
    await open(files);
  });
}
