// Connects the extension to the Highlight Anything app through `hl`, which Chrome starts as a native
// messaging host. Pages ask for their highlights through here; the host says when the library changes.
const HOST = 'app.highlightanything.host';
let port = null;
const waiting = new Map(); // page address → callbacks waiting for its highlights

function connect() {
  if (port) return port;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener(message => {
    if (message.type === 'highlights') {
      const callbacks = waiting.get(message.url) || [];
      waiting.delete(message.url);
      for (const callback of callbacks) callback(message);
    } else if (message.type === 'changed') {
      chrome.tabs.query({}).then(tabs => {
        for (const tab of tabs) if (tab.id) chrome.tabs.sendMessage(tab.id, { type: 'changed' }).catch(() => {});
      });
    }
  });
  port.onDisconnect.addListener(() => {
    port = null;
    // Pages waiting get nothing rather than hang; they try again on their next check.
    for (const callbacks of waiting.values()) for (const callback of callbacks) callback({ type: 'highlights', items: [] });
    waiting.clear();
    setTimeout(connect, 5000);
  });
  return port;
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message.type === 'highlights') {
    const callbacks = waiting.get(message.url) || [];
    callbacks.push(sendResponse);
    waiting.set(message.url, callbacks);
    if (callbacks.length === 1) connect().postMessage({ type: 'highlights', url: message.url });
    return true; // answered later
  }
  if (message.type === 'painted') connect().postMessage({ type: 'painted', url: message.url, ids: message.ids });
  return false;
});

connect();
