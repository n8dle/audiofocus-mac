// Keeps one local WebSocket to the AudioFocus app and passes along which tabs
// play audible media; AudioFocus answers with pause/play commands for a tab.
// Nothing leaves the Mac: the app listens on 127.0.0.1 only.
const URL_ = "ws://127.0.0.1:47811";

const tabs = new Map(); // tabId -> { frames: Map(frameId -> playing), ended, host }
let socket = null;
let retryDelay = 2000;
let enabled = true; // the toolbar switch; off = AudioFocus ignores this browser

function connect() {
  socket = new WebSocket(URL_);
  socket.onopen = async () => {
    retryDelay = 2000;
    const info = await browser.runtime.getBrowserInfo();
    send({ type: "hello", browser: info.name, enabled });
    sendTabs();
  };
  socket.onmessage = (event) => {
    let msg;
    try { msg = JSON.parse(event.data); } catch { return; }
    if (enabled && (msg.type === "pause" || msg.type === "play") && tabs.has(msg.tab)) {
      browser.tabs.sendMessage(msg.tab, { cmd: msg.type }).catch(() => {});
    }
  };
  socket.onclose = () => {
    socket = null;
    // AudioFocus isn't running (or quit): retry, backing off to once a minute.
    setTimeout(connect, retryDelay);
    retryDelay = Math.min(retryDelay * 2, 60000);
  };
}

function send(msg) {
  if (socket && socket.readyState === WebSocket.OPEN) socket.send(JSON.stringify(msg));
}

function sendTabs() {
  const list = [];
  for (const [id, t] of tabs) {
    const playing = [...t.frames.values()].some(Boolean);
    list.push({ id, playing, ended: !playing && t.ended, host: t.host });
  }
  send({ type: "tabs", tabs: list });
}

function setEnabled(on) {
  enabled = on;
  const dim = on ? "" : "-off";
  browser.browserAction.setIcon({ path: { 16: `icons/icon${dim}-16.png`, 32: `icons/icon${dim}-32.png` } });
  browser.browserAction.setTitle({ title: on ? "AudioFocus" : "AudioFocus (off)" });
  send({ type: "enabled", enabled: on });
}

browser.storage.local.get({ enabled: true }).then((s) => setEnabled(s.enabled));
browser.storage.onChanged.addListener((changes) => {
  if (changes.enabled) setEnabled(changes.enabled.newValue);
});

browser.runtime.onMessage.addListener((msg, sender) => {
  const tabId = sender.tab && sender.tab.id;
  if (tabId === undefined) return;
  let t = tabs.get(tabId);
  if (msg.type === "state") {
    if (!t) tabs.set(tabId, (t = { frames: new Map(), ended: false, host: msg.host }));
    t.frames.set(sender.frameId, msg.playing);
    if (sender.frameId === 0 || !t.host) t.host = msg.host;
    t.ended = msg.ended;
  } else if (msg.type === "gone" && t) {
    t.frames.delete(sender.frameId);
    if (sender.frameId === 0 || t.frames.size === 0) tabs.delete(tabId);
  } else {
    return;
  }
  sendTabs();
});

browser.tabs.onRemoved.addListener((tabId) => {
  if (tabs.delete(tabId)) sendTabs();
});

connect();
