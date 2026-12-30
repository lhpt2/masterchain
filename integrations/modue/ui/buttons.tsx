/// <reference types="@modue/plugin-types/ui" />
// Buttons on One Touch: a mute group (lit while muted) or a fader select (lit while Slide moves it).
// A tap is sent to the plugin with the button's id, as the event the plugin names in the props.
// While touched, a button lights up at once (before MasterChain answers).
import './buttons.css';

interface Item {
  id: string;
  label: string;
  /** A small line over the label ("Mute"). */
  caption?: string;
  color: string;
  on: boolean;
}
interface Props {
  event: string;
  items: Item[];
}
type Emit = (event: string, data?: unknown) => void;

export default function mount(root: HTMLElement, emit: Emit): (props: Props) => void {
  // Touch feedback: the touched button gets a class until the finger lifts (at least a moment).
  let pressed: HTMLElement | null = null;
  let since = 0;
  const release = () => {
    const button = pressed;
    pressed = null;
    if (!button) return;
    setTimeout(() => button.classList.remove('masterchain-pressed'), Math.max(0, 150 - (Date.now() - since)));
  };
  root.addEventListener('pointerdown', (e) => {
    const button = (e.target as HTMLElement).closest?.('button') as HTMLElement | null;
    if (!button) return;
    pressed = button;
    since = Date.now();
    button.classList.add('masterchain-pressed');
  });
  root.addEventListener('pointerup', release);
  root.addEventListener('pointercancel', release);
  root.addEventListener('pointerleave', release);

  return (props) =>
    render(
      root,
      <div className="masterchain-buttons">
        {(props.items ?? []).map((item) => (
          <button
            // every style value set each time: a value left out would stay from the last state
            className={item.on ? 'masterchain-button masterchain-on' : 'masterchain-button masterchain-off'}
            style={{ background: item.on ? item.color : '#1c1c1e', borderColor: item.color, color: item.on ? '#000' : '#f2f2f7' }}
            onClick={() => emit(props.event, item.id)}
          >
            {item.caption ? <span className="masterchain-caption">{item.caption}</span> : null}
            <span className="masterchain-label">{item.label}</span>
          </button>
        ))}
      </div>,
    );
}
