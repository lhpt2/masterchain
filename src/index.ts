// MasterChain for modue control decks, over MasterChain's OSC remote control (REAPER's addresses):
// faders of tracks (each mix, then its sources, as in a REAPER project exported from the mixer),
// outputs and the master on Slide (motor fader, its LEDs showing the fader's height) and Spin
// (knobs); mutes, mute groups and the safety mute on keys with their LEDs; on One Touch's screen
// mute group buttons and buttons choosing what Slide moves.
//
// modue plugins can't open UDP sockets, so the OSC messages go out through perl (part of macOS),
// and feedback (fader positions, mutes) comes back through a perl listener on the feedback port.
import type { PluginStartup } from '@modue/plugin-types';
import buttonsUI from './ui-buttons'; // ui/buttons.tsx as a string (see tsup.config.ts)

// ---- OSC ----------------------------------------------------------------------------------

// Plain JavaScript (the plugin sandbox has no Buffer). Addresses are ASCII.
const hex = (bytes: number[]) => bytes.map((b) => b.toString(16).padStart(2, '0')).join('');
const oscString = (text: string) => {
  const bytes = [...text].map((c) => c.charCodeAt(0) & 0x7f);
  do bytes.push(0);
  while (bytes.length % 4);
  return bytes;
};

/** An OSC message with one float argument, or none (a toggle), as hex. */
function encode(address: string, value?: number): string {
  const bytes = [...oscString(address), ...oscString(value === undefined ? ',' : ',f')];
  if (value !== undefined) {
    const view = new DataView(new ArrayBuffer(4));
    view.setFloat32(0, value);
    for (let i = 0; i < 4; i++) bytes.push(view.getUint8(i));
  }
  return hex(bytes);
}

/** OSC messages (or bundles) from a packet: address and first number. */
function decode(packet: DataView, out: { address: string; value: number | string }[] = []) {
  const text = (at: number): [string, number] => {
    let s = '';
    let i = at;
    while (i < packet.byteLength && packet.getUint8(i) !== 0) s += String.fromCharCode(packet.getUint8(i++));
    return [s, at + Math.ceil((s.length + 1) / 4) * 4];
  };
  const [address, afterAddress] = text(0);
  if (address === '#bundle') {
    let at = 16;
    while (at + 4 <= packet.byteLength) {
      const size = packet.getInt32(at);
      if (size <= 0 || at + 4 + size > packet.byteLength) break;
      decode(new DataView(packet.buffer, packet.byteOffset + at + 4, size), out);
      at += 4 + size;
    }
    return out;
  }
  const [tags, at] = text(afterAddress);
  const kind = tags[1];
  const room = packet.byteLength - at;
  if (kind === 'f' && room >= 4) out.push({ address, value: packet.getFloat32(at) });
  else if (kind === 'i' && room >= 4) out.push({ address, value: packet.getInt32(at) });
  else if (kind === 'd' && room >= 8) out.push({ address, value: packet.getFloat64(at) });
  else if (kind === 's') out.push({ address, value: text(at)[0] });
  else if (kind === 'T' || kind === 'F') out.push({ address, value: kind === 'T' ? 1 : 0 });
  return out;
}

const fromHex = (line: string) => {
  const bytes = new Uint8Array(line.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(line.substr(2 * i, 2), 16);
  return new DataView(bytes.buffer);
};

// One UDP packet to MasterChain: hex message, port.
const SEND =
  `perl -MSocket -e 'socket(S,PF_INET,SOCK_DGRAM,0);send(S,pack("H*",$ARGV[0]),0,sockaddr_in($ARGV[1],inet_aton("127.0.0.1")))'`;
// The feedback for a moment (LISTEN_SECONDS): every packet as a hex line. A new listener starts
// before the last one ends (SO_REUSEPORT), so no packet falls into a gap between them: macOS gives
// a packet to the socket bound last, and the one before reads what it already has.
// Short, so feedback comes soon (a listener's packets arrive when it ends): at most about
// LISTEN_SECONDS + LISTEN_EVERY_MS after MasterChain sent them.
const LISTEN_SECONDS = 0.3;
const LISTEN_EVERY_MS = 150;
// A fader moved here: MasterChain's feedback for it is ignored this long after its last move (it
// is the fader's older positions, arriving late – the LEDs and the motor fader would jump back),
// then all of it is asked for once (its dB value, the 0 dB marker).
const LOCAL_WINS_MS = 1200;
const LISTEN =
  `perl -MSocket -MTime::HiRes=time -e 'socket(S,PF_INET,SOCK_DGRAM,0);setsockopt(S,SOL_SOCKET,SO_REUSEADDR,1);setsockopt(S,SOL_SOCKET,SO_REUSEPORT,1);bind(S,sockaddr_in($ARGV[0],inet_aton("127.0.0.1")))||exit;$|=1;$t=time+$ARGV[1];while(time<$t){vec($r="",fileno(S),1)=1;if(select($r,undef,undef,0.05)){recv(S,$p,65536,0);print unpack("H*",$p),"\\n"}}'`;

// ---- Targets ------------------------------------------------------------------------------

/** MasterChain's windows, as masterchain:// commands (MasterChain's URLCommands.swift). */
const windowOptions = [
  // each one closes again if it is open (the mixer window: if it shows that tab)
  { label: 'Overview (overlay)', value: 'overview' },
  { label: 'Overview window', value: 'overview?action=toggle' },
  { label: 'Mixer window: Mixer', value: 'mixer?tab=mixer&action=toggle' },
  { label: 'Mixer window: Matrix', value: 'mixer?tab=matrix&action=toggle' },
  { label: 'Mixer window: Effects', value: 'mixer?tab=effects&action=toggle' },
  { label: 'Mixer window: Graph', value: 'mixer?tab=graph&action=toggle' },
  { label: 'Mixer window: Rules', value: 'mixer?tab=rules&action=toggle' },
  { label: 'Effects window', value: 'effects' },
  { label: 'Settings', value: 'settings?action=toggle' },
  { label: 'Menu bar menu', value: 'menu' },
];
/** The master: everything MasterChain's volume keys change, as one fader. */
const MASTER = '/masterchain/volumekeys/volume';
const range = (n: number) => Array.from({ length: n }, (_, i) => i + 1);
/** What Slide moves when it follows the fader select buttons on the screen. */
const SELECTED = '@selected';
const faderOptions = [
  { label: 'Master (volume keys)', value: MASTER },
  ...range(8).map((n) => ({ label: `Outputs ${2 * n - 1}/${2 * n}`, value: `/masterchain/output/${n}/volume` })),
  ...range(32).map((n) => ({ label: `Track ${n}`, value: `/track/${n}/volume` })),
];
const slideOptions = [{ label: 'Chosen on the screen (fader select)', value: SELECTED }, ...faderOptions];
const toggleOptions = [
  { label: 'Mute of the chosen fader', value: `${SELECTED}/mute` },
  { label: 'Solo of the chosen fader (outputs and master: mute)', value: `${SELECTED}/solo` },
  { label: 'Mute of the master (everything ticked for the volume keys)', value: '/masterchain/volumekeys/mute' },
  ...range(16).map((n) => ({ label: `Mute group ${n}`, value: `/masterchain/group/${n}/mute` })),
  ...range(32).map((n) => ({ label: `Mute track ${n}`, value: `/track/${n}/mute` })),
  ...range(32).map((n) => ({ label: `Solo track ${n}`, value: `/track/${n}/solo` })),
  ...range(8).map((n) => ({ label: `Mute outputs ${2 * n - 1}/${2 * n}`, value: `/masterchain/output/${n}/mute` })),
  { label: 'Safety mute', value: '/masterchain/mute' },
];
/** The name MasterChain sends for a fader (feedback), else the list's label. */
const nameAddress = (volume: string) => volume.replace(/\/volume$/, '/name');
/** A fader's mute (the master is outputs 1/2). */
const muteAddress = (volume: string) =>
  volume === '/master/volume' ? '/masterchain/output/1/mute' : volume.replace(/\/volume$/, '/mute');
/** A fader's solo: tracks only (outputs and the master have none). */
const soloAddress = (volume: string) => (/^\/track\/\d+\/volume$/.test(volume) ? volume.replace(/\/volume$/, '/solo') : undefined);
/** Where MasterChain sends a fader's colour (the master is outputs 1/2). */
const colorAddress = (volume: string) =>
  volume === '/master/volume'
    ? '/masterchain/output/1/color'
    : volume.replace(/^\/track\//, '/masterchain/track/').replace(/\/volume$/, '/color');
const label = (address: string) =>
  [...faderOptions, ...toggleOptions].find((o) => o.value === address)?.label ?? address;

// Any widget instance: only what is used here.
interface Instance {
  id: string;
  configuration?: unknown;
  numberOfLeds?: number;
  set?: (value: unknown) => void;
  updateProps?: (props: Record<string, unknown>) => void;
}
// A widget's settings: as it started, then each change (the change handler gets the new value;
// instance.configuration can still hold the old one).
const changes = new Map<string, Record<string, unknown>>();
const config = (instance: { id?: string; configuration?: unknown }) => ({
  ...((instance.configuration ?? {}) as Record<string, unknown>),
  ...(changes.get(instance.id ?? '') ?? {}),
});
const remember = ({ key, value }: { key: string; value: unknown }, instance: { id: string }) =>
  changes.set(instance.id, {
    ...(changes.get(instance.id) ?? {}),
    // a dropdown's choice may come as { label, value }
    [key]: value && typeof value === 'object' && 'value' in value ? (value as { value: unknown }).value : value,
  });

const plugin: PluginStartup = (configuration, store, log) => {
  const commands = configuration.useCommands();
  const port = () => Number(store.get('port') ?? 8000) || 8000;
  const feedbackPort = () => Number(store.get('feedbackPort') ?? 9000) || 0;
  const values = new Map<string, number | string>();
  const faders = new Map<string, Instance>();
  const lights = new Map<string, Instance>();
  const fills = new Map<string, Instance>(); // Slide's LEDs: the fader's height
  const groupButtons = new Map<string, Instance>();
  const selectButtons = new Map<string, Instance>();
  const selectLights = new Map<string, Instance>();
  const muteButtons = new Map<string, Instance>(); // mute of the chosen fader
  const muteEvents = new Map<string, string>(); // their tap event, by instance (one per size) // LEDs of fader select keys (Click and others)
  let stopped = false;

  /** What Slide moves when it follows the screen. */
  // Kept here, and in the store for the next start: what the store gives back right after a set
  // may still be the old value.
  let selection = String(store.get('selected') ?? MASTER);
  const selected = () => selection;
  /** Colours chosen on the select buttons, by address. */
  let colorMap = (store.get('colors') ?? {}) as Record<string, string>;
  const colors = () => colorMap;
  const setColor = (map: Record<string, string>) => {
    colorMap = map;
    store.set('colors', map);
  };

  // The address a widget controls: typed in, chosen from the list, or the screen's choice.
  // The address a widget controls: typed in, chosen from the list, or the screen's choice (also
  // when a fader or its LEDs have no setting yet).
  const address = (instance: { id?: string; configuration?: unknown }) => {
    const c = config(instance);
    const a = String(c.custom || c.target || '');
    const fader = !!instance.id && (faders.has(instance.id) || fills.has(instance.id));
    // the mute or solo of the fader chosen now (outputs and the master have no solo: their mute)
    if (a === `${SELECTED}/mute`) return muteAddress(selected());
    if (a === `${SELECTED}/solo`) return soloAddress(selected()) ?? muteAddress(selected());
    return a === SELECTED || (!a && fader) ? selected() : a;
  };
  /** A list with the names MasterChain sent (feedback) after the numbers: "Track 2 · Mic". */
  const named = (options: { label: string; value: string }[]) =>
    options.map((o) => {
      const name = values.get(o.value.replace(/\/(volume|mute|solo)$/, '/name'));
      return typeof name === 'string' && name && o.value !== MASTER ? { label: `${o.label} · ${name}`, value: o.value } : o;
    });

  /** Opens a MasterChain window: a masterchain:// command (a list entry or typed in). */
  const openWindow = (instance: Instance) => {
    const c = config(instance);
    let command = String(c.command || c.window || 'overview').replace(/^masterchain:\/\//, '');
    // windows close again when open (also for a choice saved before there was a toggle)
    if (/^(mixer|matrix|rules|graph|settings)(\?|$)/.test(command) && !/[?&]action=/.test(command)) {
      command += command.includes('?') ? '&action=toggle' : '?action=toggle';
    }
    // only what a URL may hold: no quotes or shell characters
    if (!/^[A-Za-z0-9._~\-/?=&%]+$/.test(command)) return log.warn('not a MasterChain command:', command);
    commands.executeCommandWithResponse(`open 'masterchain://${command}'`, ({ success, error }) => {
      if (!success) log.warn('MasterChain window not opened:', error);
    }, 2000);
  };
  const windowLabel = (instance: Instance) => {
    const c = config(instance);
    return String(c.label || windowOptions.find((o) => o.value === (c.command || c.window || 'overview'))?.label.replace(/ \(.*\)$/, '').replace(/^Mixer window: /, '') || c.command);
  };
  const windowButtons = new Map<string, Instance>();

  /** The fader a select button or key chooses. */
  const selectTarget = (instance: Instance) => {
    const c = config(instance);
    return String(c.custom || c.target || MASTER);
  };
  /** A colour at a tenth of its brightness. */
  const dim = (hex: string) =>
    '#' + [1, 3, 5].map((i) => Math.round(parseInt(hex.slice(i, i + 2), 16) * 0.1).toString(16).padStart(2, '0')).join('');
  /** A fader's colour: MasterChain's, else the one set on its select button (or `fallback`). */
  const colorOf = (a: string, fallback = '') => {
    const sent = values.get(colorAddress(a));
    return typeof sent === 'string' && /^#[0-9a-fA-F]{6}$/.test(sent) ? sent : fallback || colors()[a] || '';
  };
  const number = (a: string) => (typeof values.get(a) === 'number' ? (values.get(a) as number) : undefined);

  // ---- Sending: one perl at a time; a fader's newest position wins ---------------------------

  const queue = new Map<string, number | undefined>();
  let busy = false;
  const flush = () => {
    if (busy || queue.size === 0) return;
    const [addr, value] = queue.entries().next().value as [string, number | undefined];
    queue.delete(addr);
    busy = true;
    commands.executeCommandWithResponse(`${SEND} ${encode(addr, value)} ${port()}`, ({ success, error }) => {
      busy = false;
      if (!success) log.warn('OSC not sent:', error);
      flush();
    }, 2000);
  };
  const send = (addr: string, value?: number) => {
    queue.delete(addr);
    queue.set(addr, value);
    if (value !== undefined) values.set(addr, value);
    flush();
  };
  const toggle = (addr: string) => {
    send(`${addr}/toggle`);
    // shown at once; MasterChain's feedback confirms it
    values.set(addr, (number(addr) ?? 0) >= 0.5 ? 0 : 1);
    show();
  };

  // ---- What the deck shows -------------------------------------------------------------------

  const ledColor = (on: boolean) => (on ? String(store.get('onColor') ?? '#ff3b30') : '#000000');

  /** Slide's LEDs: as many lit as the fader is high, coloured by level or by the fader's colour. */
  /**
   * A fader's level in dB, from MasterChain's feedback: tracks send it (…/volume/db), outputs and
   * the master as text (…/volume/str, "+0.0 dB"). The master of the volume keys: at the top.
   */
  const decibels = (a: string): number | undefined => {
    const db = values.get(`${a}/db`);
    if (typeof db === 'number') return db;
    const text = values.get(`${a}/str`);
    const parsed = typeof text === 'string' ? parseFloat(text.replace('−', '-')) : NaN;
    if (!Number.isNaN(parsed)) return parsed;
    if (a === MASTER && number(a) !== undefined) return number(a)! >= 0.999 ? 0 : -1;
    return undefined;
  };
  /** Whether a fader stands at 0 dB (within half a dB). */
  const isZeroDB = (a: string) => {
    const db = decibels(a);
    return db !== undefined && Math.abs(db) <= 0.5;
  };

  const fill = (instance: Instance) => {
    const a = address(instance);
    const n = instance.numberOfLeds ?? 1;
    const position = Math.min(Math.max(number(a) ?? 0, 0), 1);
    const lit = Math.round(position * n);
    const c = config(instance);
    const own = colorOf(a) || String(c.ledColor || '#30d158');
    // At 0 dB (unity gain), the top lit LED – or all lit ones – in the marker's colour.
    const marker = String(c.zeroMarker || 'top');
    const atZero = marker !== 'off' && isZeroDB(a);
    const markerColor = String(c.zeroColor || '#ffffff');
    const leds = Array.from({ length: n }, (_, i) => {
      if (i >= lit) return '#000000';
      if (atZero && (marker === 'all' || i === lit - 1)) return markerColor;
      if (c.ledMode === 'color') return own;
      const height = (i + 1) / n; // green, then yellow, red near the top
      return height > 0.9 ? '#ff3b30' : height > 0.7 ? '#ffcc00' : '#30d158';
    });
    instance.set?.(c.ledDirection === 'down' ? leds.reverse() : leds);
  };

  /** The mute button for the fader Slide moves: its name, lit while muted. */
  /** The button(s) for the fader Slide moves: mute, solo, or both (mute left, solo right). */
  const muteProps = (instance: Instance) => {
    const c = config(instance);
    const a = selected();
    const name = values.get(nameAddress(a));
    const title = typeof name === 'string' && name ? name : label(a);
    const button = (id: string, caption: string, color: string) => ({ id, label: title, caption, color, on: (number(id) ?? 0) >= 0.5 });
    const mute = button(muteAddress(a), 'Mute', String(c.color || '#ff3b30'));
    const soloID = soloAddress(a);
    const solo = soloID && button(soloID, 'Solo', String(c.soloColor || '#ffcc00'));
    const kind = String(c.kind || 'mute');
    return {
      event: muteEvents.get(instance.id) ?? 'masterchain-mute-selected',
      // outputs and the master have no solo: the whole button mutes
      items: !solo ? [mute] : kind === 'solo' ? [solo] : kind === 'both' ? [mute, solo] : [mute],
    };
  };

  const groupProps = (instance: Instance) => {
    const c = config(instance);
    const n = Number(c.group || 1);
    const a = `/masterchain/group/${n}/mute`;
    return {
      event: 'masterchain-mute',
      items: [{ id: a, label: String(c.label || `Mute group ${n}`), color: String(c.color || '#ff3b30'), on: (number(a) ?? 0) >= 0.5 }],
    };
  };
  const selectProps = (instance: Instance) => {
    const c = config(instance);
    const a = String(c.custom || c.target || MASTER);
    const name = values.get(nameAddress(a));
    return {
      event: 'masterchain-select',
      items: [{ id: a, label: typeof name === 'string' && name ? name : label(a), color: colorOf(a, String(c.color || '')) || '#0a84ff', on: a === selected() }],
    };
  };

  const show = (changed?: Set<string>) => {
    const affected = (a: string) =>
      !changed || [a, nameAddress(a), colorAddress(a), `${a}/db`, `${a}/str`].some((x) => changed.has(x));
    for (const instance of faders.values()) {
      const a = address(instance);
      if (instance.set && number(a) !== undefined && affected(a)) instance.set(Math.round(number(a)! * 100));
    }
    for (const instance of lights.values()) {
      const a = address(instance);
      // following the chosen fader: off while its state isn't known yet
      const follows = String(config(instance).target ?? '').startsWith(SELECTED);
      if (instance.set && (number(a) !== undefined || follows) && affected(a)) {
        instance.set(Array(instance.numberOfLeds ?? 1).fill(ledColor((number(a) ?? 0) >= 0.5)));
      }
    }
    for (const instance of fills.values()) if (affected(address(instance))) fill(instance);
    for (const instance of groupButtons.values()) instance.updateProps?.(groupProps(instance));
    for (const instance of selectButtons.values()) instance.updateProps?.(selectProps(instance));
    for (const instance of muteButtons.values()) instance.updateProps?.(muteProps(instance));
    for (const instance of selectLights.values()) {
      const a = selectTarget(instance);
      const chosen = a === selected();
      const color = colorOf(a, String(config(instance).color || '')) || '#0a84ff';
      // the chosen fader's key lit in its colour, the others dimmed
      instance.set?.(Array(instance.numberOfLeds ?? 1).fill(chosen ? color : dim(color)));
    }
  };

  // ---- Feedback: motor faders, LEDs and buttons follow MasterChain ---------------------------

  // Overlapping listeners, one started every LISTEN_EVERY_MS while feedback is on.
  let listener: ReturnType<typeof setInterval> | undefined;
  const receive = (output: unknown) => {
    const changed = new Set<string>();
    const now = Date.now();
    for (const line of String(output ?? '').split('\n')) {
      if (!/^[0-9a-f]+$/.test(line)) continue;
      for (const { address: a, value } of decode(fromHex(line))) {
        if (now - (movedAt.get(a.replace(/\/(db|str)$/, '')) ?? 0) < LOCAL_WINS_MS) continue;
        values.set(a, value);
        changed.add(a);
      }
    }
    if (changed.size) show(changed);
  };

  // Faders moved here (by address): when, and the one refresh after the last move.
  const movedAt = new Map<string, number>();
  let refreshAfterMove: ReturnType<typeof setTimeout> | undefined;
  const moved = (a: string) => {
    movedAt.set(a, Date.now());
    if (refreshAfterMove) clearTimeout(refreshAfterMove);
    refreshAfterMove = setTimeout(() => {
      refreshAfterMove = undefined;
      refresh();
    }, LOCAL_WINS_MS);
  };
  let listeningOn = 0;
  const listen = (restart = false) => {
    if (listener && !restart && listeningOn === feedbackPort()) return;
    listeningOn = feedbackPort();
    if (listener) clearInterval(listener);
    listener = undefined;
    if (stopped || !feedbackPort()) return;
    const start = () => commands.executeCommandWithResponse(`${LISTEN} ${feedbackPort()} ${LISTEN_SECONDS}`, ({ output }) => receive(output), 2000);
    start();
    listener = setInterval(start, LISTEN_EVERY_MS);
  };

  /** Asks MasterChain for all its feedback again (what a fader stands at, before it moves). */
  const refresh = () => {
    if (feedbackPort()) send('/masterchain/refresh');
  };

  /** The screen chose another fader for Slide: the motor fader and its LEDs go there. */
  /**
   * Sets a fader to 0 dB: tracks (mixes, sources) by their dB address, outputs and the master at
   * the top (an output's gain is its position squared, so the top is 0 dB).
   */
  const toZeroDB = (a: string) => {
    if (/^\/track\/\d+\/volume$/.test(a)) send(`${a}/db`, 0);
    else if (a === '/master/volume' || /^\/masterchain\/output\/\d+\/volume$/.test(a)) send(a, 1);
    else return; // the master of the volume keys: no one 0 dB for outputs and mixes together
    moved(a);
    show();
  };

  // A second tap or press on the same select button within DOUBLE_MS: the fader to 0 dB.
  const DOUBLE_MS = 400;
  let lastSelect = { address: '', at: 0 };
  const select = (a: string) => {
    const now = Date.now();
    const double = lastSelect.address === a && now - lastSelect.at < DOUBLE_MS;
    lastSelect = { address: a, at: double ? 0 : now };
    selection = a;
    store.set('selected', a);
    show();
    if (double) toZeroDB(a);
    else if (number(a) === undefined) refresh();
  };

  // ---- Widgets ------------------------------------------------------------------------------

  const customField = {
    key: 'custom',
    name: 'Or an OSC address',
    description: 'Any of MasterChain\'s OSC addresses, e.g. /track/3/pan (instead of the list)',
  };

  configuration
    .registerSlider({ name: 'MasterChain fader', modules: ['slide'] })
    .addDropdown({ key: 'target', name: 'MasterChain fader', defaultValue: SELECTED, source: async () => named(slideOptions), refreshSourceSeconds: 5 })
    .addInput(customField)
    .registerOnInitializeHandler((instance) => {
      faders.set(instance.id, instance as unknown as Instance);
      show();
      listen();
    })
    .registerOnDeactivateHandler((id) => faders.delete(id))
    .registerOnConfigurationChangeHandler((p, instance) => {
      remember(p, instance);
      show();
    })
    .registerOnChangeHandler((value, instance) => {
      faders.set(instance.id, instance as unknown as Instance);
      const a = address(instance);
      if (!a) return;
      moved(a);
      send(a, value / 100);
      for (const led of fills.values()) if (address(led) === a) fill(led);
    });

  configuration
    .registerLedCluster({ name: 'MasterChain fader light' })
    .addDropdown({ key: 'target', name: 'Follows', defaultValue: SELECTED, source: async () => named(slideOptions), refreshSourceSeconds: 5 })
    .addDropdown({
      key: 'ledMode',
      name: 'LED colour',
      defaultValue: 'level',
      source: async () => [
        { label: 'By level (green, yellow, red)', value: 'level' },
        { label: 'The fader\'s colour', value: 'color' },
      ],
    })
    .addDropdown({
      key: 'zeroMarker',
      name: '0 dB',
            description: 'How the LEDs show that the fader stands at 0 dB (unity gain)',
      defaultValue: 'top',
      source: async () => [
        { label: 'Top lit LED in the 0 dB colour', value: 'top' },
        { label: 'All lit LEDs in the 0 dB colour', value: 'all' },
        { label: 'Not shown', value: 'off' },
      ],
    })
    .addColor({ key: 'zeroColor', name: '0 dB colour', defaultValue: '#ffffff' })
    .registerOnInitializeHandler((instance) => {
      fills.set(instance.id, instance as unknown as Instance);
      fill(instance as unknown as Instance);
      listen();
    })
    .registerOnDeactivateHandler((id) => fills.delete(id))
    .registerOnConfigurationChangeHandler((p, instance) => {
      remember(p, instance);
      fill(instance as unknown as Instance);
    });

  // Slide with its LEDs: the set's settings reach all three.
  configuration.registerLedSlideLedGroup({
    name: 'MasterChain fader with lights',
    leftLedWidgetName: 'MasterChain fader light',
    slideWidgetName: 'MasterChain fader',
    rightLedWidgetName: 'MasterChain fader light',
    default: true,
    fields: (set) =>
      set
        .addDropdown({ key: 'target', name: 'MasterChain fader', defaultValue: SELECTED, source: async () => named(slideOptions), refreshSourceSeconds: 5 })
        .addDropdown({
          key: 'ledMode',
          name: 'LED colour',
          section: 'LEDs',
          defaultValue: 'level',
          source: async () => [
            { label: 'By level (green, yellow, red)', value: 'level' },
            { label: 'The fader\'s colour', value: 'color' },
          ],
        })
        .addColor({ key: 'ledColor', name: 'Colour (when no select button sets one)', section: 'LEDs', defaultValue: '#30d158' })
        .addDropdown({
          key: 'ledDirection',
          name: 'LEDs fill',
          section: 'LEDs',
          defaultValue: 'up',
          source: async () => [
            { label: 'From the first LED', value: 'up' },
            { label: 'From the last LED', value: 'down' },
          ],
        })
        .addDropdown({
          key: 'zeroMarker',
          name: '0 dB',
          section: 'LEDs',
          description: 'How the LEDs show that the fader stands at 0 dB (unity gain)',
          defaultValue: 'top',
          source: async () => [
            { label: 'Top lit LED in the 0 dB colour', value: 'top' },
            { label: 'All lit LEDs in the 0 dB colour', value: 'all' },
            { label: 'Not shown', value: 'off' },
          ],
        })
        .addColor({ key: 'zeroColor', name: '0 dB colour', section: 'LEDs', defaultValue: '#ffffff' }),
  });

  configuration
    .registerKnob({ name: 'MasterChain knob', modules: ['spin'] })
    .addDropdown({ key: 'target', name: 'MasterChain fader', source: async () => named(slideOptions), refreshSourceSeconds: 5 })
    .addInput(customField)
    .registerOnChangeHandler((value, instance) => {
      const a = address(instance);
      if (a) {
        // turned on from the value shown here, not from late feedback
        moved(a);
        send(a, Math.min(1, Math.max(0, (number(a) ?? 0.75) + value * 0.02)));
      }
      show(new Set([a]));
    });

  configuration
    .registerKey({ name: 'MasterChain switch' })
    .addDropdown({ key: 'target', name: 'MasterChain switch', source: async () => named(toggleOptions), refreshSourceSeconds: 5 })
    .addInput(customField)
    .registerOnKeyDownHandler((instance) => {
      const a = address(instance);
      if (a) toggle(a);
    });

  configuration
    .registerLedCluster({ name: 'MasterChain switch light' })
    .addDropdown({ key: 'target', name: 'MasterChain switch', source: async () => named(toggleOptions), refreshSourceSeconds: 5 })
    .addInput(customField)
    .registerOnInitializeHandler((instance) => {
      lights.set(instance.id, instance as unknown as Instance);
      show();
      listen();
    })
    .registerOnDeactivateHandler((id) => lights.delete(id))
    .registerOnConfigurationChangeHandler((p, instance) => {
      remember(p, instance);
      show();
    });

  // Fader select on keys (Click and others): a press makes Slide move this fader; its LEDs
  // light in the fader's colour while it is chosen.
  const selectFields = (sdk: { addDropdown: Function; addInput: Function; addColor: Function }) =>
    sdk
      .addDropdown({ key: 'target', name: 'Fader', description: 'What Slide moves after a press', source: async () => named(faderOptions), refreshSourceSeconds: 5 })
      .addInput(customField)
      .addColor({ key: 'color', name: 'Colour', description: 'Used until MasterChain sends the fader\'s own colour', defaultValue: '#0a84ff' });
  const keepColor = (instance: Instance) => {
    const color = String(config(instance).color || '');
    if (color) setColor({ ...colors(), [selectTarget(instance)]: color });
  };

  selectFields(configuration.registerKey({ name: 'MasterChain fader select key' }))
    .registerOnConfigurationChangeHandler((p: { key: string; value: unknown }, instance: Instance) => {
      remember(p, instance);
      keepColor(instance);
      show();
    })
    .registerOnKeyDownHandler((instance: Instance) => select(selectTarget(instance)));

  selectFields(configuration.registerLedCluster({ name: 'MasterChain fader select light' }))
    .registerOnInitializeHandler((instance: Instance) => {
      selectLights.set(instance.id, instance);
      keepColor(instance);
      show();
      listen();
    })
    .registerOnDeactivateHandler((id: string) => {
      selectLights.delete(id);
      changes.delete(id);
    })
    .registerOnConfigurationChangeHandler((p: { key: string; value: unknown }, instance: Instance) => {
      remember(p, instance);
      keepColor(instance);
      show();
    });

  configuration.registerLedKeyLedGroup({
    name: 'MasterChain fader select with lights',
    leftLedWidgetName: 'MasterChain fader select light',
    keyWidgetName: 'MasterChain fader select key',
    rightLedWidgetName: 'MasterChain fader select light',
    fields: (set) => selectFields(set),
  });

  configuration.registerLedKeyLedGroup({
    name: 'MasterChain switch with lights',
    leftLedWidgetName: 'MasterChain switch light',
    keyWidgetName: 'MasterChain switch',
    rightLedWidgetName: 'MasterChain switch light',
    default: true,
  });

  // ---- One Touch: mute group buttons, fader select buttons ------------------------------------

  // In three sizes (rows × columns): one cell, two cells wide, two cells high.
  for (const [rows, columns, size] of [
    [1, 1, ''],
    [1, 2, ' (wide)'],
    [2, 1, ' (tall)'],
  ] as const) {
    configuration
      .registerDisplay({ name: `MasterChain mute (chosen fader)${size}` })
      .setSize(rows, columns)
      .setUI(buttonsUI, { items: [] })
      .addDropdown({
        key: 'kind',
        name: 'Button',
        defaultValue: 'mute',
        source: async () => [
          { label: 'Mute', value: 'mute' },
          { label: 'Solo', value: 'solo' },
          { label: 'Mute and solo (left: mute, right: solo)', value: 'both' },
        ],
      })
      .addColor({ key: 'color', name: 'Colour when muted', defaultValue: '#ff3b30' })
      .addColor({ key: 'soloColor', name: 'Colour when soloed', defaultValue: '#ffcc00' })
      .registerOnInitializeHandler((instance) => {
        muteButtons.set(instance.id, instance as unknown as Instance);
        muteEvents.set(instance.id, `masterchain-mute-selected-${rows}x${columns}`);
        instance.updateProps?.(muteProps(instance as unknown as Instance));
        listen();
      })
      .registerOnDeactivateHandler((id) => {
        muteButtons.delete(id);
        muteEvents.delete(id);
        changes.delete(id);
      })
      .registerOnConfigurationChangeHandler((p, instance) => {
        remember(p, instance);
        instance.updateProps?.(muteProps(instance as unknown as Instance));
      })
      // the mute of the fader chosen now
      // the tapped half's address (mute or solo of the chosen fader)
      .registerEventHandler(`masterchain-mute-selected-${rows}x${columns}`, (id) => {
        if (id) toggle(String(id));
      });
  }

  // ---- MasterChain's windows: on a key or on One Touch ------------------------------------------

  const windowFields = (sdk: { addDropdown: Function; addInput: Function }) =>
    sdk
      .addDropdown({ key: 'window', name: 'Window', defaultValue: 'overview', source: async () => windowOptions })
      .addInput({
        key: 'command',
        name: 'Or a MasterChain command',
        description: 'Any masterchain:// command instead, e.g. effects?action=show&output=3/4 or scene?name=Live',
      })
      .addInput({ key: 'label', name: 'Label', description: 'Shown on the touch button (empty: the window\'s name)' });

  windowFields(configuration.registerKey({ name: 'MasterChain window' }))
    .registerOnConfigurationChangeHandler((p: { key: string; value: unknown }, instance: Instance) => remember(p, instance))
    .registerOnKeyDownHandler((instance: Instance) => openWindow(instance));

  const windowProps = (instance: Instance) => ({
    event: 'masterchain-window',
    items: [{ id: instance.id, label: windowLabel(instance), color: '#8e8e93', on: false }],
  });
  windowFields(configuration.registerDisplay({ name: 'MasterChain window button' }).setSize(1, 1).setUI(buttonsUI, { items: [] }))
    .registerOnInitializeHandler((instance: Instance) => {
      windowButtons.set(instance.id, instance);
      instance.updateProps?.(windowProps(instance));
    })
    .registerOnDeactivateHandler((id: string) => {
      windowButtons.delete(id);
      changes.delete(id);
    })
    .registerOnConfigurationChangeHandler((p: { key: string; value: unknown }, instance: Instance) => {
      remember(p, instance);
      instance.updateProps?.(windowProps(instance));
    })
    // the tapped button's instance id (events reach every widget of the plugin)
    .registerEventHandler('masterchain-window', (id: unknown) => {
      const button = windowButtons.get(String(id));
      if (button) openWindow(button);
    });

  configuration
    .registerDisplay({ name: 'MasterChain mute group' })
    .setSize(1, 1)
    .setUI(buttonsUI, { items: [] })
    .addDropdown({
      key: 'group',
      name: 'Mute group',
      description: 'As MasterChain\'s mixer lists its mute groups',
      defaultValue: '1',
      source: async () => range(16).map((n) => ({ label: `Mute group ${n}`, value: String(n) })),
    })
    .addInput({ key: 'label', name: 'Label', description: 'Shown on the button (empty: "Mute group n")' })
    .addColor({ key: 'color', name: 'Colour when muted', defaultValue: '#ff3b30' })
    .registerOnInitializeHandler((instance) => {
      groupButtons.set(instance.id, instance as unknown as Instance);
      instance.updateProps?.(groupProps(instance as unknown as Instance));
      listen();
    })
    .registerOnDeactivateHandler((id) => {
      groupButtons.delete(id);
      changes.delete(id);
    })
    .registerOnConfigurationChangeHandler((p, instance) => {
      remember(p, instance);
      instance.updateProps?.(groupProps(instance as unknown as Instance));
    })
    // the button's own address comes with the tap (events reach every widget of the plugin)
    .registerEventHandler('masterchain-mute', (id) => toggle(String(id)));

  configuration
    .registerDisplay({ name: 'MasterChain fader select' })
    .setSize(1, 1)
    .setUI(buttonsUI, { items: [] })
    .addDropdown({ key: 'target', name: 'Fader', description: 'What Slide moves after a tap', source: async () => named(faderOptions), refreshSourceSeconds: 5 })
    .addInput(customField)
    .addColor({ key: 'color', name: 'Colour', description: 'Used until MasterChain sends the fader\'s own colour', defaultValue: '#0a84ff' })
    .registerOnInitializeHandler((instance) => {
      selectButtons.set(instance.id, instance as unknown as Instance);
      const c = config(instance);
      const a = String(c.custom || c.target || MASTER);
      setColor({ ...colors(), [a]: String(c.color || '#0a84ff') });
      instance.updateProps?.(selectProps(instance as unknown as Instance));
      listen();
    })
    .registerOnDeactivateHandler((id) => {
      selectButtons.delete(id);
      changes.delete(id);
    })
    .registerOnConfigurationChangeHandler((p, instance) => {
      remember(p, instance);
      const c = config(instance);
      const a = String(c.custom || c.target || MASTER);
      setColor({ ...colors(), [a]: String(c.color || '#0a84ff') });
      show();
    })
    .registerEventHandler('masterchain-select', (id) => select(String(id)));

  // The plugin's own settings: MasterChain's OSC ports, the switch LEDs' colour.
  configuration
    .useConfiguration()
    .addInput({ key: 'port', name: 'MasterChain OSC port', description: 'As in MasterChain: Settings → Remote control → OSC → Port', defaultValue: 8000 }, 'number', { min: 1, max: 65535 })
    .addInput(
      { key: 'feedbackPort', name: 'Feedback port', description: 'MasterChain sends feedback here: set "Send feedback to" 127.0.0.1 and this port in MasterChain. 0: no feedback', defaultValue: 9000 },
      'number',
      { min: 0, max: 65535 },
    )
    .addColor({ key: 'onColor', name: 'Switch LED colour when on', defaultValue: '#ff3b30' })
    .registerOnConfigurationChangeHandler(({ key }) => {
      if (key === 'onColor') show();
      if (key === 'feedbackPort') {
        listen(true);
        setTimeout(refresh, 200);
      }
    });

  listen();
  // once the first listener is up
  setTimeout(refresh, 200);
  log.info('MasterChain plugin started');
  return () => {
    stopped = true;
    if (listener) clearInterval(listener);
  };
};

export = plugin;
