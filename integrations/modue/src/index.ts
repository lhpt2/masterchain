// MasterChain for modue control decks: faders of MasterChain's outputs, mixes and sources on Slide
// (motor fader) and Spin (knobs), mutes and mute groups on keys (with their LEDs), and a plugin's
// graphics – a loudness meter, say – on One Touch's screen, touches going back to the plugin.
//
// MasterChain must run on this Mac with Settings → Remote control → modue on: this plugin talks to
// it over a WebSocket on 127.0.0.1 (the protocol is described in MasterChain's ModueBridge.swift).
import type { PluginStartup } from '@modue/plugin-types';
import viewUI from './ui-view'; // ui/view.tsx as a string (see tsup.config.ts)

interface Target {
  id: string;
  title: string;
}
interface View {
  slot: string;
  title: string;
}
type Message =
  | { type: 'targets'; faders: Target[]; toggles: Target[]; views: View[] }
  | { type: 'values'; values: Record<string, number> }
  | { type: 'frame'; slot: string; image: string };

// Any widget instance: the SDK's types differ per widget kind; only what is used here.
interface Instance {
  id: string;
  isActive: boolean;
  configuration: Record<string, unknown>;
  numberOfLeds?: number;
  set?: (value: unknown) => void;
  updateProps?: (props: Record<string, unknown>) => void;
}

const CELL = { width: 116, height: 113, gap: 8 };
const pixels = (cells: number, size: number) => cells * size + (cells - 1) * CELL.gap;

const plugin: PluginStartup = (configuration, store, log) => {
  // ---- The connection to MasterChain -------------------------------------------------------

  let socket: WebSocket | undefined;
  let open = false;
  let retry: ReturnType<typeof setTimeout> | undefined;
  let stopped = false;
  let targets: { faders: Target[]; toggles: Target[]; views: View[] } = { faders: [], toggles: [], views: [] };
  const values = new Map<string, number>();
  // The active widgets, by instance id.
  const faders = new Map<string, Instance>();
  const lights = new Map<string, Instance>();
  const screens = new Map<string, { instance: Instance; width: number; height: number }>();
  // Settings of a set (key + LEDs) arrive on each member; the LEDs take the key's target.
  const port = () => Number(store.get('port') ?? 18763) || 18763;

  const send = (message: Record<string, unknown>) => {
    if (open && socket) socket.send(JSON.stringify(message));
  };

  const connect = () => {
    if (stopped || socket) return;
    const ws = new WebSocket(`ws://127.0.0.1:${port()}`);
    socket = ws;
    ws.onopen = () => {
      open = true;
      send({ type: 'hello' });
      for (const id of screens.keys()) requestView(id);
    };
    ws.onmessage = (event: MessageEvent) => receive(String(event.data));
    ws.onclose = () => {
      open = false;
      socket = undefined;
      if (!stopped) retry = setTimeout(connect, 2000);
    };
    ws.onerror = () => ws.close();
  };

  const receive = (text: string) => {
    let message: Message;
    try {
      message = JSON.parse(text);
    } catch {
      return;
    }
    switch (message.type) {
      case 'targets':
        targets = { faders: message.faders, toggles: message.toggles, views: message.views };
        break;
      case 'values':
        for (const [id, value] of Object.entries(message.values)) values.set(id, value);
        showValues(Object.keys(message.values));
        break;
      case 'frame':
        for (const { instance } of screens.values()) {
          if (instance.configuration.slot === message.slot) instance.updateProps?.({ image: message.image });
        }
        break;
    }
  };

  /** The targets list as a dropdown, once MasterChain has sent it (or what is known). */
  const options = async (list: () => Target[] | View[]) => {
    connect();
    for (let i = 0; i < 15 && list().length === 0; i++) await new Promise((r) => setTimeout(r, 100));
    return list().map((t) => ('slot' in t ? { label: t.title, value: t.slot } : { label: t.title, value: t.id }));
  };

  // ---- Feedback: motor faders, LEDs --------------------------------------------------------

  const ledColor = (on: boolean) => (on ? String(store.get('onColor') ?? '#ff3b30') : '#000000');

  const showValues = (ids?: string[]) => {
    for (const instance of faders.values()) {
      const target = String(instance.configuration.target ?? '');
      if (instance.set && values.has(target) && (!ids || ids.includes(target))) instance.set(Math.round(values.get(target)! * 100));
    }
    for (const instance of lights.values()) {
      const target = String(instance.configuration.target ?? '');
      if (instance.set && values.has(target) && (!ids || ids.includes(target))) {
        instance.set(Array(instance.numberOfLeds ?? 1).fill(ledColor(values.get(target)! >= 0.5)));
      }
    }
  };

  // ---- Plugin views ------------------------------------------------------------------------

  const requestView = (id: string) => {
    const screen = screens.get(id);
    const slot = screen?.instance.configuration.slot;
    if (!screen || !slot) return;
    send({ type: 'view', slot, width: screen.width, height: screen.height, fps: Number(screen.instance.configuration.fps ?? 15) });
  };

  const releaseView = (slot: unknown) => {
    if (slot && ![...screens.values()].some((s) => s.instance.configuration.slot === slot)) send({ type: 'unview', slot });
  };

  // ---- Widgets -----------------------------------------------------------------------------

  const faderField = {
    key: 'target',
    name: 'MasterChain fader',
    description: 'The output, mix or source this control moves',
    source: () => options(() => targets.faders),
    refreshSourceSeconds: 5,
  };
  const toggleField = {
    key: 'target',
    name: 'MasterChain switch',
    description: 'What the key switches: a mute group, the mute of a mix, a source or outputs, or the safety mute',
    source: () => options(() => targets.toggles),
    refreshSourceSeconds: 5,
  };

  configuration
    .registerSlider({ name: 'MasterChain fader', modules: ['slide'] })
    .addDropdown(faderField)
    .registerOnInitializeHandler((instance) => {
      faders.set(instance.id, instance as unknown as Instance);
      connect();
      showValues();
    })
    .registerOnDeactivateHandler((id) => faders.delete(id))
    .registerOnConfigurationChangeHandler(() => showValues())
    .registerOnChangeHandler((value, instance) => {
      const target = (instance.configuration as Record<string, unknown>).target;
      if (target) send({ type: 'set', id: target, value: value / 100 });
    });

  configuration
    .registerKnob({ name: 'MasterChain knob', modules: ['spin'] })
    .addDropdown(faderField)
    .registerOnInitializeHandler(() => connect())
    .registerOnChangeHandler((value, instance) => {
      const target = (instance.configuration as Record<string, unknown>).target;
      if (target) send({ type: 'step', id: target, delta: value });
    });

  configuration
    .registerKey({ name: 'MasterChain switch' })
    .addDropdown(toggleField)
    .registerOnInitializeHandler(() => connect())
    .registerOnKeyDownHandler((instance) => {
      const target = (instance.configuration as Record<string, unknown>).target;
      if (target) send({ type: 'press', id: target });
    });

  configuration
    .registerLedCluster({ name: 'MasterChain switch light' })
    .addDropdown(toggleField)
    .registerOnInitializeHandler((instance) => {
      lights.set(instance.id, instance as unknown as Instance);
      connect();
      showValues();
    })
    .registerOnDeactivateHandler((id) => lights.delete(id))
    .registerOnConfigurationChangeHandler(() => showValues());

  configuration.registerLedKeyLedGroup({
    name: 'MasterChain switch with lights',
    leftLedWidgetName: 'MasterChain switch light',
    keyWidgetName: 'MasterChain switch',
    rightLedWidgetName: 'MasterChain switch light',
    default: true,
  });

  // A plugin's graphics in two sizes (rows × columns of One Touch's grid).
  for (const [rows, columns, label] of [
    [2, 2, 'small'],
    [2, 4, 'wide'],
  ] as const) {
    const width = pixels(columns, CELL.width);
    const height = pixels(rows, CELL.height);
    configuration
      .registerDisplay({ name: `MasterChain plugin view (${label})` })
      .setSize(rows, columns)
      .setUI(viewUI, { image: '', title: 'Choose a plugin in the settings' })
      .addDropdown({
        key: 'slot',
        name: 'Plugin',
        description: 'A plugin with graphics in one of MasterChain\'s chains (a JSFX plugin)',
        source: () => options(() => targets.views),
        refreshSourceSeconds: 5,
      })
      .addDropdown({
        key: 'fps',
        name: 'Frames per second',
        defaultValue: '15',
        source: async () => ['5', '10', '15', '20', '30'].map((v) => ({ label: v, value: v })),
      })
      .registerOnInitializeHandler((instance) => {
        screens.set(instance.id, { instance: instance as unknown as Instance, width, height });
        connect();
        const view = targets.views.find((v) => v.slot === (instance.configuration as Record<string, unknown>).slot);
        instance.updateProps?.({ title: view?.title ?? '' });
        requestView(instance.id);
      })
      .registerOnDeactivateHandler((id) => {
        const slot = screens.get(id)?.instance.configuration.slot;
        screens.delete(id);
        releaseView(slot);
      })
      .registerOnConfigurationChangeHandler(({ key }, instance) => {
        if (key === 'slot' || key === 'fps') {
          instance.updateProps?.({ image: '' });
          requestView(instance.id);
        }
      })
      // Touches from the UI (ui/view.tsx): 0…1 of the view.
      .registerEventHandler('pointer', (data, instance) => {
        const slot = (instance.configuration as Record<string, unknown>).slot;
        const p = data as { x: number; y: number; down?: boolean };
        if (slot && instance.id) send({ type: 'pointer', slot, x: p.x, y: p.y, down: p.down });
      });
  }

  // The plugin's own settings: where MasterChain listens, the LEDs' colour.
  configuration
    .useConfiguration()
    .addInput({ key: 'port', name: 'MasterChain port', description: 'As in MasterChain: Settings → Remote control → modue', defaultValue: 18763 }, 'number', { min: 1024, max: 65535 })
    .addColor({ key: 'onColor', name: 'LED colour when on', defaultValue: '#ff3b30' })
    .registerOnConfigurationChangeHandler(({ key }) => {
      if (key === 'port') socket?.close();
      if (key === 'onColor') showValues();
    });

  connect();
  log.info('MasterChain plugin started');
  return () => {
    stopped = true;
    if (retry) clearTimeout(retry);
    socket?.close();
  };
};

export = plugin;
