// A tray application's menu. Not a Radix DropdownMenu, which would open outside the popout.

import { Box, Button, Flex, Separator, Text } from "@radix-ui/themes";
import { ChevronDown, ChevronRight, Circle, CircleDot, Square, SquareCheck } from "lucide-preact";
import { useState } from "preact/hooks";
import { call } from "../../../bar/src/common";
import { show } from "../../../bar/src/popout";
import styles from "./TrayMenu.module.css";

const keyOf = (entry: any) => `${entry.depth} ${entry.label}`;

function visibleEntries(menu: any[], unfolded: Set<string>) {
  let hidden = Infinity;
  return menu.filter((entry) => {
    if (entry.depth > hidden) return false;
    hidden = entry.submenu && !unfolded.has(keyOf(entry)) ? entry.depth : Infinity;
    return true;
  });
}

function Mark({ toggle, checked, icon }: any) {
  if (toggle === "checkmark") return checked ? <SquareCheck /> : <Square />;
  if (icon) return <img src={icon} alt="" />;
  if (toggle) return checked ? <CircleDot /> : <Circle />;
  return <Box width="15px" />;
}

function Entry({ entry, open, onChoose }: any) {
  const { label, depth, enabled, separator, submenu, toggle, checked } = entry;
  if (separator) return <Separator size="4" my="1" />;
  return (
    <Button
      className={`md-list-button ${styles.entry}`}
      variant="ghost"
      color="gray"
      highContrast
      role="menuitem"
      disabled={!enabled}
      aria-checked={toggle ? checked : undefined}
      style={{ margin: 0, paddingLeft: 8 + depth * 16 }}
      onClick={onChoose}
    >
      <Mark {...entry} />
      <Text truncate align="left" style={{ flex: 1 }}>
        {label}
      </Text>
      {submenu && (open ? <ChevronDown /> : <ChevronRight />)}
    </Button>
  );
}

export function TrayMenu({ item, menu }: any) {
  const [unfolded, setUnfolded] = useState(() => new Set<string>());
  const choose = (entry: any) => {
    if (!entry.submenu) {
      call("tray.menu_click", { id: item, entry: entry.id, path: entry.path });
      return show(null);
    }
    const next = new Set(unfolded);
    if (!next.delete(keyOf(entry))) next.add(keyOf(entry));
    setUnfolded(next);
  };
  return (
    <Flex direction="column" p="2" minHeight="0" overflowY="auto" role="menu">
      {visibleEntries(menu, unfolded).map((entry) => (
        <Entry key={entry.id} entry={entry} open={unfolded.has(keyOf(entry))} onChoose={() => choose(entry)} />
      ))}
    </Flex>
  );
}
