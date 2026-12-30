/// <reference types="@modue/plugin-types/ui" />
// Buttons on One Touch: a mute group (lit while muted) or a fader select (lit while Slide moves it).
// A tap is sent to the plugin as 'tap' with the button's id.
import './buttons.css';

interface Item {
  id: string;
  label: string;
  color: string;
  on: boolean;
}
interface Props {
  items: Item[];
}
type Emit = (event: string, data?: unknown) => void;

export default function mount(root: HTMLElement, emit: Emit): (props: Props) => void {
  return (props) =>
    render(
      root,
      <div className="masterchain-buttons">
        {(props.items ?? []).map((item) => (
          <button
            className={item.on ? 'masterchain-button masterchain-on' : 'masterchain-button'}
            style={item.on ? { background: item.color, borderColor: item.color } : { borderColor: item.color }}
            onClick={() => emit('tap', item.id)}
          >
            {item.label}
          </button>
        ))}
      </div>,
    );
}
