// Which MasterChain device each tab plays to, by its number (1–16; null: the default output).
// Kept while Firefox runs (in session storage where Firefox has it).
"use strict";

const routes = new Map();
const store = browser.storage.session || null;

async function restore() {
  if (!store) return;
  const saved = (await store.get("routes")).routes || {};
  for (const [tab, slot] of Object.entries(saved)) routes.set(Number(tab), slot);
  for (const tab of routes.keys()) badge(tab);
}

function save() {
  if (store) store.set({ routes: Object.fromEntries(routes) });
}

/// The device's number on the toolbar button.
const button = browser.action || browser.browserAction;

function badge(tabId) {
  const slot = routes.get(tabId);
  button.setBadgeText({ tabId, text: slot ? String(slot) : "" }).catch(() => {});
  button.setBadgeBackgroundColor({ tabId, color: "#2f6fd6" }).catch(() => {});
}

function set(tabId, slot) {
  if (slot) routes.set(tabId, slot);
  else routes.delete(tabId);
  badge(tabId);
  save();
}

browser.runtime.onMessage.addListener((message, sender) => {
  switch (message.type) {
    // A page (re)loaded: where its tab plays to.
    case "hello":
      return Promise.resolve({ slot: routes.get(sender.tab.id) || null });
    // The page confirmed a device (Firefox's chooser).
    case "chosen":
      set(sender.tab.id, message.slot);
      return;
    // The popup.
    case "get":
      return Promise.resolve({ slot: routes.get(message.tabId) || null });
    case "set":
      set(message.tabId, message.slot);
      // All frames get it; the page itself (frame 0) answers.
      return browser.tabs
        .sendMessage(message.tabId, { type: "route", slot: message.slot })
        .catch(() => ({ ok: false, error: "noPage" }));
  }
});

browser.tabs.onRemoved.addListener(tabId => {
  routes.delete(tabId);
  save();
});

restore();
