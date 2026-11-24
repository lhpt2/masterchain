// Which MasterChain device each tab plays to (by its name, e.g. "MasterChain Tab 1"); null:
// the default output. Kept while Firefox runs (in session storage where Firefox has it).
"use strict";

const routes = new Map();
const store = browser.storage.session || null;

async function restore() {
  if (!store) return;
  const saved = (await store.get("routes")).routes || {};
  for (const [tab, label] of Object.entries(saved)) routes.set(Number(tab), label);
  for (const tab of routes.keys()) badge(tab);
}

function save() {
  if (store) store.set({ routes: Object.fromEntries(routes) });
}

/// The device's number on the toolbar button ("1" for MasterChain Tab 1).
function badge(tabId) {
  const label = routes.get(tabId);
  const text = label ? (label.match(/\d+$/) || ["•"])[0] : "";
  browser.browserAction.setBadgeText({ tabId, text }).catch(() => {});
  browser.browserAction.setBadgeBackgroundColor({ tabId, color: "#2f6fd6" }).catch(() => {});
}

function set(tabId, label) {
  if (label) routes.set(tabId, label);
  else routes.delete(tabId);
  badge(tabId);
  save();
}

browser.runtime.onMessage.addListener((message, sender) => {
  switch (message.type) {
    // A page (re)loaded: where its tab plays to.
    case "hello":
      return Promise.resolve({ label: routes.get(sender.tab.id) || null });
    // The page confirmed a device (Firefox's chooser): remember what was chosen.
    case "chosen":
      set(sender.tab.id, message.label);
      return;
    // The popup.
    case "get":
      return Promise.resolve({ label: routes.get(message.tabId) || null });
    case "set":
      set(message.tabId, message.label);
      return browser.tabs
        .sendMessage(message.tabId, { type: "route", label: message.label })
        .catch(() => ({ ok: false, error: "noPage" }));
  }
});

browser.tabs.onRemoved.addListener(tabId => {
  routes.delete(tabId);
  save();
});

restore();
