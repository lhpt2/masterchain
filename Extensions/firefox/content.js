// Plays the page's <audio> and <video> elements on the MasterChain device chosen for its tab
// (HTMLMediaElement.setSinkId), also the ones that appear later. Firefox shows the device only
// after the site was allowed to use it (its chooser, once per site): until then a small box in
// the page asks for the click Firefox needs.
"use strict";

(() => {
  if (window.__masterchainTabs) return;
  window.__masterchainTabs = true;

  const STORAGE = "masterchainDevices"; // origin → device name → deviceId
  let label = null; // the device chosen for this tab (null: default output)
  let deviceId = ""; // its ID for this site ("" : default)
  let chooser = null;

  const supported = typeof HTMLMediaElement.prototype.setSinkId === "function";

  async function storedId(name) {
    const all = (await browser.storage.local.get(STORAGE))[STORAGE] || {};
    return (all[location.origin] || {})[name] || null;
  }

  async function storeId(name, id) {
    const all = (await browser.storage.local.get(STORAGE))[STORAGE] || {};
    all[location.origin] = Object.assign(all[location.origin] || {}, { [name]: id });
    await browser.storage.local.set({ [STORAGE]: all });
  }

  /// The device's ID, if this site may use it already (Firefox lists it then).
  async function listedId(name) {
    try {
      const devices = await navigator.mediaDevices.enumerateDevices();
      const device = devices.find(d => d.kind === "audiooutput" && d.label === name);
      return device ? device.deviceId : null;
    } catch {
      return null;
    }
  }

  async function apply(element) {
    if (!supported || element.sinkId === deviceId) return true;
    try {
      await element.setSinkId(deviceId);
      return true;
    } catch (error) {
      console.warn("[MasterChain Tabs] setSinkId:", error.name, error.message);
      return false;
    }
  }

  async function applyAll() {
    const results = await Promise.all([...document.querySelectorAll("audio, video")].map(apply));
    return results.every(Boolean);
  }

  /// Sends the tab to a device (null: the default output). Returns what happened.
  async function route(name) {
    if (!supported) return { ok: false, error: "setSinkId" };
    label = name;
    removeChooser();
    if (!name) {
      deviceId = "";
      await applyAll();
      return { ok: true };
    }
    const id = (await listedId(name)) || (await storedId(name));
    if (id) {
      deviceId = id;
      if (await applyAll()) return { ok: true };
    }
    // Firefox wants the site allowed first: through its chooser, after a click in the page.
    showChooser(name);
    return { ok: false, error: "needsClick" };
  }

  function removeChooser() {
    if (chooser) chooser.remove();
    chooser = null;
  }

  function showChooser(name) {
    removeChooser();
    const box = document.createElement("div");
    box.style.cssText = [
      "position:fixed", "top:12px", "right:12px", "z-index:2147483647", "max-width:320px",
      "padding:10px 12px", "border-radius:10px", "background:#2f6fd6", "color:#fff",
      "font:13px/1.4 system-ui,sans-serif", "box-shadow:0 4px 16px rgba(0,0,0,.3)", "cursor:pointer",
    ].join(";");
    box.textContent = `MasterChain: click here, then choose “${name}” – Firefox asks once for this site.`;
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
        label = device.label;
        await storeId(device.label, device.deviceId);
        await applyAll();
        browser.runtime.sendMessage({ type: "chosen", label: device.label });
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
    if (!label) return;
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (!(node instanceof Element)) continue;
        if (node.matches("audio, video")) apply(node);
        node.querySelectorAll && node.querySelectorAll("audio, video").forEach(apply);
      }
    }
  }).observe(document.documentElement, { childList: true, subtree: true });

  // Elements outside the document (new Audio()) can't be found; when one in it starts
  // playing, make sure it plays to the device (e.g. after a player reset it).
  document.addEventListener("play", event => {
    if (label && event.target instanceof HTMLMediaElement) apply(event.target);
  }, true);

  browser.runtime.onMessage.addListener(message => {
    if (message.type === "route") return route(message.label);
  });

  // Reloaded, or a new page in the tab: where it plays to.
  browser.runtime.sendMessage({ type: "hello" }).then(answer => {
    if (answer && answer.label) route(answer.label);
  }).catch(() => {});
})();
