// Runs in every frame. No polling and no DOM observers: it only reacts to the
// media events the page fires anyway, and messages the background script when
// this frame starts or stops playing something audible.
(() => {
  const playing = new Set(); // audible <video>/<audio> elements playing in this frame
  const pausedByUs = new Set();
  let reported = false;
  let known = false; // the background script knows about this frame

  // Live call audio (Google Meet, Zoom, Discord...) plays a MediaStream: it can't be
  // paused like a video, and pausing it would silence the other people in the call.
  const isCall = (m) => typeof MediaStream !== "undefined" && m.srcObject instanceof MediaStream;
  const audible = (m) => !isCall(m) && !m.paused && !m.ended && !m.muted && m.volume > 0;

  function report(ended) {
    const now = playing.size > 0;
    if (now === reported) return;
    reported = now;
    known = true;
    browser.runtime
      .sendMessage({ type: "state", playing: now, ended: !now && ended, host: location.hostname })
      .catch(() => {});
  }

  function onMediaEvent(event) {
    const m = event.target;
    if (!(m instanceof HTMLMediaElement)) return;
    if (audible(m)) playing.add(m);
    else playing.delete(m);
    report(event.type === "ended");
  }

  // Media events don't bubble, but they do pass through the capture phase.
  for (const type of ["playing", "pause", "ended", "emptied", "volumechange"]) {
    document.addEventListener(type, onMediaEvent, { capture: true, passive: true });
  }

  // Leaving the page: its media is gone.
  addEventListener("pagehide", () => {
    if (!known) return;
    known = reported = false;
    playing.clear();
    browser.runtime.sendMessage({ type: "gone" }).catch(() => {});
  });

  browser.runtime.onMessage.addListener((msg) => {
    if (msg.cmd === "pause") {
      for (const m of playing) {
        pausedByUs.add(m);
        m.pause();
      }
    } else if (msg.cmd === "play") {
      for (const m of pausedByUs) {
        if (m.isConnected && m.paused) m.play().catch(() => {});
      }
      pausedByUs.clear();
    }
  });
})();
