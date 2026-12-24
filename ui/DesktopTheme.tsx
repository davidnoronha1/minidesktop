import { AppTheme } from "@aerogel/ui/theme";
import { LucideProvider } from "lucide-preact";
import type { ComponentProps } from "preact";
import { useLayoutEffect } from "preact/hooks";
import "./desktop.css";

interface DesktopThemeProps extends ComponentProps<typeof AppTheme> {
  iconSize?: number;
  layout?: "column" | "widget";
  nativeControls?: boolean;
}

export function DesktopTheme({
  iconSize = 16, layout, nativeControls, children, className, ...props
}: DesktopThemeProps) {
  useLayoutEffect(() => {
    const meta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]');
    if (meta) meta.content = getComputedStyle(document.documentElement).getPropertyValue("--md-panel").trim();
  }, []);

  const classes = [className, layout && `md-${layout}`, nativeControls && "md-native-controls"].filter(Boolean).join(" ");
  return (
    <AppTheme appearance="dark" accentColor="indigo" grayColor="slate" className={classes} {...props}>
      <LucideProvider size={iconSize}>{children}</LucideProvider>
    </AppTheme>
  );
}
