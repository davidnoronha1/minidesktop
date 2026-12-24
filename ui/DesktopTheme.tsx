import { AppTheme } from "@aerogel/ui/theme";
import type { ComponentProps } from "preact";
import "./desktop.css";

export function DesktopTheme(props: ComponentProps<typeof AppTheme>) {
  return <AppTheme appearance="dark" accentColor="indigo" grayColor="slate" {...props} />;
}
