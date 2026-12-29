// MasterChain for modue control decks, over MasterChain's OSC remote control (REAPER's addresses):
// faders of tracks (each mix, then its sources, as in a REAPER project exported from the mixer),
// outputs and the master on Slide (motor fader) and Spin (knobs); mutes, mute groups and the safety
// mute on keys with their LEDs.
//
// modue plugins can't open UDP sockets, so the OSC messages go out through perl (part of macOS),
// and feedback (fader positions, mutes) comes back through a perl listener on the feedback port.
import type { PluginStartup } from '@modue/plugin-types';

// Any widget instance: only what is used here.
interface Instance {
  id: string;
  configuration: Record<string, unknown>;
  numberOfLeds?: number;
  set?: (value: unknown) => void;
}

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
function decode(packet: DataView, out: { address: string; value: number }[] = []) {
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
// The feedback for a second: every packet as a hex line.
const LISTEN =
  `perl -MSocket -e 'socket(S,PF_INET,SOCK_DGRAM,0);setsockopt(S,SOL_SOCKET,SO_REUSEADDR,1);bind(S,sockaddr_in($ARGV[0],inet_aton("127.0.0.1")))||exit;$|=1;$t=time+1;while(time<$t){vec($r="",fileno(S),1)=1;if(select($r,undef,undef,0.2)){recv(S,$p,65536,0);print unpack("H*",$p),"\\n"}}'`;

// ---- Targets ------------------------------------------------------------------------------

const range = (n: number) => Array.from({ length: n }, (_, i) => i + 1);
const faderOptions = [
  { label: 'Master (outputs 1/2)', value: '/master/volume' },
  ...range(8).map((n) => ({ label: `Outputs ${2 * n - 1}/${2 * n}`, value: `/masterchain/output/${n}/volume` })),
  ...range(32).map((n) => ({ label: `Track ${n}`, value: `/track/${n}/volume` })),
];
const toggleOptions = [
  ...range(16).map((n) => ({ label: `Mute group ${n}`, value: `/masterchain/group/${n}/mute` })),
  ...range(32).map((n) => ({ label: `Mute track ${n}`, value: `/track/${n}/mute` })),
  ...range(32).map((n) => ({ label: `Solo track ${n}`, value: `/track/${n}/solo` })),
  ...range(8).map((n) => ({ label: `Mute outputs ${2 * n - 1}/${2 * n}`, value: `/masterchain/output/${n}/mute` })),
  { label: 'Safety mute', value: '/masterchain/mute' },
];

const plugin: PluginStartup = (configuration, store, log) => {
  const commands = configuration.useCommands();
  const port = () => Number(store.get('port') ?? 8000) || 8000;
  const feedbackPort = () => Number(store.get('feedbackPort') ?? 9000) || 0;
  const values = new Map<string, number>();
  const faders = new Map<string, Instance>();
  const lights = new Map<string, Instance>();
  let stopped = false;

  // The address a widget controls: chosen from the list, or typed in.
  const address = (instance: { configuration?: unknown }) => {
    const c = instance.configuration as Record<string, unknown>;
    return String(c.custom || c.target || '');
  };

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

  // ---- Feedback: motor faders and LEDs follow MasterChain ------------------------------------

  const ledColor = (on: boolean) => (on ? String(store.get('onColor') ?? '#ff3b30') : '#000000');
  const show = (changed?: Set<string>) => {
    for (const instance of faders.values()) {
      const a = address(instance);
      if (instance.set && values.has(a) && (!changed || changed.has(a))) instance.set(Math.round(values.get(a)! * 100));
    }
    for (const instance of lights.values()) {
      const a = address(instance);
      if (instance.set && values.has(a) && (!changed || changed.has(a))) {
        instance.set(Array(instance.numberOfLeds ?? 1).fill(ledColor(values.get(a)! >= 0.5)));
      }
    }
  };

  let listening = false;
  const listen = () => {
    if (stopped || listening || !feedbackPort() || faders.size + lights.size === 0) return;
    listening = true;
    commands.executeCommandWithResponse(`${LISTEN} ${feedbackPort()}`, ({ output }) => {
      listening = false;
      const changed = new Set<string>();
      for (const line of String(output ?? '').split('\n')) {
        if (!/^[0-9a-f]+$/.test(line)) continue;
        for (const { address: a, value } of decode(fromHex(line))) {
          values.set(a, value);
          changed.add(a);
        }
      }
      if (changed.size) show(changed);
      setTimeout(listen, 0);
    }, 3000);
  };

  // ---- Widgets ------------------------------------------------------------------------------

  const customField = {
    key: 'custom',
    name: 'Or an OSC address',
    description: 'Any of MasterChain\'s OSC addresses, e.g. /track/3/pan (instead of the list)',
  };

  configuration
    .registerSlider({ name: 'MasterChain fader', modules: ['slide'] })
    .addDropdown({ key: 'target', name: 'MasterChain fader', source: async () => faderOptions })
    .addInput(customField)
    .registerOnInitializeHandler((instance) => {
      faders.set(instance.id, instance as unknown as Instance);
      show();
      listen();
    })
    .registerOnDeactivateHandler((id) => faders.delete(id))
    .registerOnConfigurationChangeHandler(() => show())
    .registerOnChangeHandler((value, instance) => {
      const a = address(instance);
      if (a) send(a, value / 100);
    });

  configuration
    .registerKnob({ name: 'MasterChain knob', modules: ['spin'] })
    .addDropdown({ key: 'target', name: 'MasterChain fader', source: async () => faderOptions })
    .addInput(customField)
    .registerOnChangeHandler((value, instance) => {
      const a = address(instance);
      if (a) send(a, Math.min(1, Math.max(0, (values.get(a) ?? 0.75) + value * 0.02)));
    });

  configuration
    .registerKey({ name: 'MasterChain switch' })
    .addDropdown({ key: 'target', name: 'MasterChain switch', source: async () => toggleOptions })
    .addInput(customField)
    .registerOnKeyDownHandler((instance) => {
      const a = address(instance);
      if (a) send(`${a}/toggle`);
    });

  configuration
    .registerLedCluster({ name: 'MasterChain switch light' })
    .addDropdown({ key: 'target', name: 'MasterChain switch', source: async () => toggleOptions })
    .addInput(customField)
    .registerOnInitializeHandler((instance) => {
      lights.set(instance.id, instance as unknown as Instance);
      show();
      listen();
    })
    .registerOnDeactivateHandler((id) => lights.delete(id))
    .registerOnConfigurationChangeHandler(() => show());

  configuration.registerLedKeyLedGroup({
    name: 'MasterChain switch with lights',
    leftLedWidgetName: 'MasterChain switch light',
    keyWidgetName: 'MasterChain switch',
    rightLedWidgetName: 'MasterChain switch light',
    default: true,
  });

  // The plugin's own settings: MasterChain's OSC ports, the LEDs' colour.
  configuration
    .useConfiguration()
    .addInput({ key: 'port', name: 'MasterChain OSC port', description: 'As in MasterChain: Settings → Remote control → OSC → Port', defaultValue: 8000 }, 'number', { min: 1, max: 65535 })
    .addInput(
      { key: 'feedbackPort', name: 'Feedback port', description: 'MasterChain sends feedback here: set "Send feedback to" 127.0.0.1 and this port in MasterChain. 0: no feedback', defaultValue: 9000 },
      'number',
      { min: 0, max: 65535 },
    )
    .addColor({ key: 'onColor', name: 'LED colour when on', defaultValue: '#ff3b30' })
    .registerOnConfigurationChangeHandler(({ key }) => {
      if (key === 'onColor') show();
      if (key === 'feedbackPort') listen();
    });

  log.info('MasterChain plugin started');
  return () => {
    stopped = true;
  };
};

export = plugin;
