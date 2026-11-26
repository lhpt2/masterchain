# Changelog – MasterChain Tabs (Firefox extension)

From 1.3.0 on, the extension has the version of the MasterChain it comes with (its devices and
mixer); the versions before it (0.x) were made while the feature was developed.

## 1.8.1 – 2026-11-26 (with MasterChain 1.8.1, `v1.8.1-firefox-tabs`)

- No changes of its own: the release with MasterChain 1.8.1.

## 1.6.1 – 2026-11-25 (with MasterChain 1.6.1, `v1.6.1-firefox-tabs`)

- No changes of its own: the release with MasterChain 1.6.1.

## 1.5.1 – 2026-11-25 (with MasterChain 1.5.1, `v1.5.1-firefox-tabs`)

- No changes of its own: the release with MasterChain 1.5.1.

## 1.4.1 – 2026-11-25 (with MasterChain 1.4.1, `v1.4.1-firefox-tabs`)

- Devices added in MasterChain (Tab 5–16): the ones the site knows are listed with the
  standard ones, the others under "Devices added in MasterChain" (Firefox lists a device for a
  site only once it was chosen there).

## 1.3.1 – 2026-11-24 (with MasterChain 1.3.1, `v1.3.1-firefox-tabs`)

- The release with MasterChain 1.3.1 on `feature-firefox-tabs`: everything below.

## 0.3.1

- The popup shows what the page plays and how much of it goes to the device (media elements,
  script-played media, Web Audio, frames).

## 0.3.0

- A script in the page itself (Manifest V3, `world: MAIN`, from the page's start) also sends
  media played by scripts (`new Audio()`, shadow DOM) and Web Audio to the device.
- Embedded frames follow the page where Firefox lets them.
- Needs Firefox 128 and the permission for all sites.

## 0.2.1

- A tab sent back to a device it played to before opens a fresh stream (through the default
  output first).

## 0.2.0

- Devices are known by their number (MasterChain Tab 1–4), so they can be renamed in
  MasterChain; the popup shows the names the site knows them by.

## 0.1.0

- Sends a tab's `<audio>` and `<video>` elements to a MasterChain device (`setSinkId`), also
  ones that appear later; the device per tab on the toolbar button; Firefox's chooser once per
  site.
