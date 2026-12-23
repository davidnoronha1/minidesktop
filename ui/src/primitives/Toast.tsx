import { cx } from "../cx";

export interface ToastProps {
  id?: string;
  message: string;
  kind?: "ok" | "err";
  show: boolean;
}

export function Toast({ id, message, kind = "ok", show }: ToastProps) {
  return (
    <div id={id} class={cx("ui-toast", kind, show && "show")} role="status">
      {message}
    </div>
  );
}
