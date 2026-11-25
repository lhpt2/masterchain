// Plays the page's <audio> and <video> elements on the MasterChain device chosen for its tab
// (HTMLMediaElement.setSinkId), also the ones that appear later. Firefox shows the device only
// after the site was allowed to use it (its chooser, once per site): until then a small box in
// the page asks for the click Firefox needs.
//
// Devices are known by their number (MasterChain Tab 1–4, and 5–16 when added in MasterChain):
// their names can be changed in
// MasterChain. Per site, the device chosen in Firefox's chooser for a number is kept.
"use strict";

(() => {
  if (window.__masterchainTabs) return;
  window.__masterchainTabs = true;

  const STORAGE = "masterchainSlots"; // origin → number → { id, label }
  let slot = null; // the device chosen for this tab (its number; null: default output)
  let deviceId = ""; // its ID for this site ("" : default)
  let chooser = null;

  const supported = typeof HTMLMediaElement.prototype.setSinkId === "function";
  // Embedded frames follow the page quietly (Firefox lets a frame of another site choose a
  // device only if the page allows it): no box, no answer to the popup.
  const isTop = window === window.top;

  /// The page script (page.js) routes what this script can't reach: elements played without
  /// being in the page, Web Audio.
  function tellPage(renew) {
    document.dispatchEvent(new CustomEvent("masterchain-sink", { detail: JSON.stringify({ id: deviceId, renew }) }));
  }

  async function stored() {
    const all = (await browser.storage.local.get(STORAGE))[STORAGE] || {};
    return all[location.origin] || {};
  }

  async function store(number, id, label) {
    const all = (await browser.storage.local.get(STORAGE))[STORAGE] || {};
    all[location.origin] = Object.assign(all[location.origin] || {}, { [number]: { id, label } });
    await browser.storage.local.set({ [STORAGE]: all });
  }

  /// The devices this site may use (Firefox lists them by name then).
  async function listed() {
    try {
      return (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === "audiooutput");
    } catch {
      return [];
    }
  }

  /// The ID of device `number` for this site: the one chosen for it before, if Firefox still
  /// lists it; otherwise one named "MasterChain Tab n" (its default name).
  async function idFor(number) {
    const devices = await listed();
    const known = (await stored())[number];
    if (known && devices.some(d => d.deviceId === known.id)) return known.id;
    const byName = devices.find(d => d.label === `MasterChain Tab ${number}`);
    if (byName) return byName.deviceId;
    return known ? known.id : null;
  }

  async function apply(element, renew = false) {
    if (!supported || (element.sinkId === deviceId && !renew)) return true;
    try {
      // Changing the device of an element that played somewhere before: through the default
      // output first, so Firefox opens a fresh stream on the device (going back to a device it
      // used before often stayed silent).
      if (renew && element.sinkId !== "") await element.setSinkId("");
      await element.setSinkId(deviceId);
      return true;
    } catch (error) {
      console.warn("[MasterChain Tabs] setSinkId:", error.name, error.message);
      return false;
    }
  }

  async function applyAll(renew = false) {
    const results = await Promise.all([...document.querySelectorAll("audio, video")].map(e => apply(e, renew)));
    return results.every(Boolean);
  }

  /// Sends the tab to device `number` (null: the default output). Returns what happened.
  async function route(number) {
    if (!supported) return { ok: false, error: "setSinkId" };
    slot = number;
    removeChooser();
    if (!number) {
      deviceId = "";
      tellPage(false);
      await applyAll();
      return { ok: true };
    }
    const id = await idFor(number);
    if (id) {
      deviceId = id;
      tellPage(true);
      if (await applyAll(true)) return { ok: true };
    }
    // Firefox wants the site allowed first: through its chooser, after a click in the page.
    if (isTop) showChooser(number);
    return { ok: false, error: "needsClick" };
  }

  function removeChooser() {
    if (chooser) chooser.remove();
    chooser = null;
  }

  function showChooser(number) {
    removeChooser();
    const box = document.createElement("div");
    box.style.cssText = [
      "position:fixed", "top:12px", "right:12px", "z-index:2147483647", "max-width:320px",
      "padding:10px 12px", "border-radius:10px", "background:#2f6fd6", "color:#fff",
      "font:13px/1.4 system-ui,sans-serif", "box-shadow:0 4px 16px rgba(0,0,0,.3)", "cursor:pointer",
    ].join(";");
    box.textContent = `MasterChain: click here, then choose MasterChain device ${number} (“MasterChain Tab ${number}” unless renamed) – Firefox asks once for this site.`;
    const close = document.createElement("span");
    close.textContent = " ✕";
    close.style.cssText = "margin-left:6px;opacity:.8";
    close.addEventListener("click", event => {
      event.stopPropagation();
      removeChooser();
    });
    box.appendChild(close);
    box.addEventListener("click", async () => {
      try {
        const device = await navigator.mediaDevices.selectAudioOutput();
        deviceId = device.deviceId;
        await store(number, device.deviceId, device.label);
        tellPage(true);
        await applyAll();
        browser.runtime.sendMessage({ type: "chosen", slot: number, label: device.label });
        removeChooser();
      } catch (error) {
        box.firstChild.textContent = `MasterChain: ${error.name} – ${error.message}`;
      }
    });
    (document.body || document.documentElement).appendChild(box);
    chooser = box;
  }

  // Elements that appear later (the next video, a player built afterwards).
  new MutationObserver(records => {
    if (!slot) return;
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (!(node instanceof Element)) continue;
        if (node.matches("audio, video")) apply(node);
        node.querySelectorAll && node.querySelectorAll("audio, video").forEach(apply);
      }
    }
  }).observe(document, { childList: true, subtree: true });

  // Elements outside the document (new Audio()) can't be found; when one in it starts
  // playing, make sure it plays to the device (e.g. after a player reset it).
  document.addEventListener("play", event => {
    if (slot && event.target instanceof HTMLMediaElement) apply(event.target);
  }, true);

  browser.runtime.onMessage.addListener(message => {
    if (message.type === "route") {
      if (!isTop) {
        route(message.slot);
        return;
      }
      return route(message.slot);
    }
    if (!isTop) return;
    // The popup: what this page plays and where (to find what isn't routed).
    if (message.type === "status") {
      document.dispatchEvent(new CustomEvent("masterchain-status"));
      let page = {};
      try {
        page = JSON.parse(document.documentElement.dataset.masterchainStatus || "{}");
      } catch {}
      const elements = [...document.querySelectorAll("audio, video")];
      return Promise.resolve({
        elements: elements.length,
        elementsRouted: elements.filter(e => e.sinkId === deviceId).length,
        frames: document.querySelectorAll("iframe, frame").length,
        ...page,
      });
    }
    // The popup: the names this site knows the devices by – the standard ones (1–4) always,
    // added ones (5–16) when Firefox lists them or the site chose them before.
    if (message.type === "names") {
      return Promise.all([stored(), listed()]).then(([known, devices]) => {
        const names = {};
        for (let n = 1; n <= 16; n++) {
          const id = known[n] && known[n].id;
          const device = devices.find(d => d.deviceId === id) || devices.find(d => d.label === `MasterChain Tab ${n}`);
          const name = device ? device.label : known[n] ? known[n].label : null;
          if (n <= 4 || name) names[n] = name;
        }
        return names;
      });
    }
  });

  // Reloaded, or a new page in the tab: where it plays to.
  browser.runtime.sendMessage({ type: "hello" }).then(answer => {
    if (answer && answer.slot) route(answer.slot);
  }).catch(() => {});
})();
