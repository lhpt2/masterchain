"use strict";

// The MasterChain devices by number (their names can be changed in MasterChain), and the
// default output: the standard ones (1–4), and added ones (5–16) the page knows.
const standardSlots = [null, 1, 2, 3, 4];

const messages = {
  needsClick: "Click the blue box in the page, then choose the device – Firefox asks once per site.",
  setSinkId: "Firefox can't choose audio outputs yet: set media.setsinkid.enabled to true in about:config.",
  noPage: "This page can't be routed (Firefox's own pages, or reload the page once after installing).",
};

async function main() {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  const { slot } = await browser.runtime.sendMessage({ type: "get", tabId: tab.id });
  // The names this site knows the devices by (renamed in MasterChain, or the defaults).
  const names = await browser.tabs.sendMessage(tab.id, { type: "names" }).catch(() => ({}));
  const added = Object.keys(names || {}).map(Number).filter(n => n > 4).sort((a, b) => a - b);
  // The tab's device too, if the page doesn't list it (any more).
  if (slot > 4 && !added.includes(slot)) added.push(slot);
  const slots = standardSlots.concat(added);
  // Devices added in MasterChain that this site doesn't know yet (Firefox lists a device for a
  // site only once it was chosen there): folded away.
  const more = [];
  for (let n = 5; n <= 16; n++) if (!added.includes(n)) more.push(n);
  const list = document.getElementById("choices");
  const status = document.getElementById("status");
  const buttons = [];
  const addButton = (choice, parent) => {
    const button = document.createElement("button");
    button.textContent = choice
      ? (names && names[choice]) || `MasterChain Tab ${choice}`
      : "Default output";
    if (choice === slot) button.classList.add("current");
    button.addEventListener("click", async () => {
      const result = await browser.runtime.sendMessage({ type: "set", tabId: tab.id, slot: choice });
      for (const other of buttons) other.classList.toggle("current", other === button);
      status.textContent = result && !result.ok ? messages[result.error] || result.error || "" : "";
    });
    buttons.push(button);
    parent.appendChild(button);
  };
  for (const choice of slots) addButton(choice, list);
  if (more.length) {
    const fold = document.createElement("details");
    const summary = document.createElement("summary");
    summary.textContent = "Devices added in MasterChain (Tab 5–16)";
    fold.appendChild(summary);
    for (const choice of more) addButton(choice, fold);
    list.appendChild(fold);
  }
}

/// What the page plays and how much of it goes to the device (to find what isn't routed).
async function details(tabId) {
  const s = await browser.tabs.sendMessage(tabId, { type: "status" }, { frameId: 0 }).catch(() => null);
  if (!s) return;
  document.getElementById("details").textContent =
    `In the page: ${s.elementsRouted}/${s.elements} media elements on the device; played by scripts: ` +
    `${s.playedRouted ?? "?"}/${s.played ?? "?"}; Web Audio: ${s.audioContexts ?? "?"}; frames: ${s.frames}` +
    (s.frames ? " (frames of other sites may still play to the default output)" : "");
}

main().then(async () => {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  details(tab.id);
});
