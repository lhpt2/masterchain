/// <reference types="@modue/plugin-types/ui" />
// A MasterChain plugin's graphics on One Touch: the frames MasterChain sends, touches going back to
// the plugin as its mouse (0…1 of the view).
import './view.css';

interface Props {
  image: string;
  title: string;
}

type Emit = (event: string, data?: unknown) => void;

export default function mount(root: HTMLElement, emit: Emit): (props: Props) => void {
  let down = false;
  const point = (event: PointerEvent | MouseEvent) => {
    const rect = root.getBoundingClientRect();
    return { x: (event.clientX - rect.left) / Math.max(rect.width, 1), y: (event.clientY - rect.top) / Math.max(rect.height, 1) };
  };
  root.addEventListener('pointerdown', (e) => {
    down = true;
    emit('pointer', { ...point(e), down: true });
  });
  root.addEventListener('pointermove', (e) => {
    if (down) emit('pointer', point(e));
  });
  const up = (e: PointerEvent) => {
    if (!down) return;
    down = false;
    emit('pointer', { ...point(e), down: false });
  };
  root.addEventListener('pointerup', up);
  root.addEventListener('pointercancel', up);

  return (props) =>
    render(
      root,
      <div className="masterchain-view">
        {props.image ? <img className="masterchain-view-image" src={props.image} /> : <span className="masterchain-view-title">{props.title || 'MasterChain'}</span>}
      </div>,
    );
}
