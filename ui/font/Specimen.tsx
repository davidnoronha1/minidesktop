import { Button, Card, Flex, Heading, Select, Text } from "@radix-ui/themes";
import { ChevronRight, RotateCcw } from "lucide-preact";
import { useEffect, useId, useRef, useState } from "preact/hooks";
import { loadFace, type Axis, type Family, type FontEntry } from "../../font/src/fonts";
import { neutralButton } from "../controlStyles";
import styles from "./App.module.css";

function useFace(font: FontEntry, detail = false) {
  const element = useRef<HTMLDivElement>(null);
  const family = `md-font-${useId()}`;
  const [axes, setAxes] = useState<Axis[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    setFailed(false);
    setAxes(null);
    let active = true;
    let loaded: FontFace | undefined;
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting) return;
      observer.disconnect();
      void loadFace(font, family, detail).then(({ face, axes }) => {
        if (!active) return;
        document.fonts.add(face);
        loaded = face;
        setAxes(axes);
      }).catch(() => {
        if (active) setFailed(true);
      });
    }, { rootMargin: "200px" });
    observer.observe(element.current!);
    return () => {
      active = false;
      observer.disconnect();
      if (loaded) document.fonts.delete(loaded);
    };
  }, [font, family, detail]);

  return { element, family: `"${family}", sans-serif`, axes, failed };
}

interface RangeProps {
  label: string;
  value: number;
  min: number;
  max: number;
  step?: number;
  unit?: string;
  onChange: (value: number) => void;
}

export function Range({ label, value, min, max, step = 1, unit, onChange }: RangeProps) {
  return (
    <div className={styles.range}>
      <Flex justify="between" align="baseline" gap="2">
        <Text size="2" weight="medium">{label}</Text>
        <Text asChild size="2" color="indigo"><output>{Number(value.toFixed(2))}{unit}</output></Text>
      </Flex>
      <input type="range" aria-label={label} value={value} min={min} max={max} step={step}
        style={{ "--fill": `${100 * (value - min) / (max - min)}%` }}
        onInput={(event) => onChange(event.currentTarget.valueAsNumber)} />
    </div>
  );
}

export function FamilyCard({ group, text, onOpen }: {
  group: Family; text: string; onOpen: () => void;
}) {
  const font = group.faces[0];
  const { element, family, axes, failed } = useFace(font);
  const count = group.faces.length;
  return (
    <div ref={element}>
      <Card asChild className={styles.card}>
        <button type="button" onClick={onOpen} aria-label={`Try ${group.name}`}>
          <Flex align="center" justify="between" gap="3">
            <Text size="3" weight="medium">{group.name}</Text>
            <Flex align="center" gap="1" flexShrink="0">
              <Text size="1" color="gray">
                {count > 1 ? `${count} styles` : font.axes?.length ? "Variable" : font.style}
              </Text>
              <ChevronRight size={14} />
            </Flex>
          </Flex>
          <span className={styles.specimen} aria-busy={!axes && !failed}>
            {axes && <span dir="auto" style={{ fontFamily: family }}>{text}</span>}
            {failed && <Text size="2" color="gray">Preview unavailable</Text>}
          </span>
        </button>
      </Card>
    </div>
  );
}

export const passage = `The quick brown fox jumps over the lazy dog.

At six in the morning, the city was still quiet. Light fell across the rooftops, and the first tram rattled past the bakery. By the time we reached the river, the streets were full of bicycles.

“Which way to the station?” she asked. The sign read 2.5 km, just beyond the old bridge.`;

export function FamilyView({ group, text, setText }: {
  group: Family; text: string; setText: (text: string) => void;
}) {
  const [font, setFont] = useState(group.faces[0]);
  const [size, setSize] = useState(36);
  const [leading, setLeading] = useState(1.4);
  const [values, setValues] = useState<Record<string, number>>({});
  const { element, family, axes, failed } = useFace(font, true);

  function reset() {
    setValues({});
    setSize(36);
    setLeading(1.4);
  }

  const settings = axes?.map((axis) => `"${axis.tag}" ${values[axis.tag] ?? axis.default}`).join(", ");
  return (
    <div ref={element} className={styles.detail}>
      <aside className={styles.options}>
        <Heading as="h2" size="6">{group.name}</Heading>
        {group.faces.length === 1 ? <Text color="gray" size="2">{font.style}</Text> : (
          <Flex direction="column" gap="2">
            <Text size="2" color="gray">Style</Text>
            <Select.Root value={font.id} onValueChange={(id) => {
              setFont(group.faces.find((face) => face.id === id)!);
              setValues({});
            }}>
              <Select.Trigger aria-label="Style" />
              <Select.Content>
                {group.faces.map((face) => (
                  <Select.Item key={face.id} value={face.id} title={face.source}>{face.style}</Select.Item>
                ))}
              </Select.Content>
            </Select.Root>
          </Flex>
        )}
        <Range label="Size" min={10} max={144} value={size} unit=" px" onChange={setSize} />
        <Range label="Line height" min={0.8} max={2.4} step={0.05} value={leading} onChange={setLeading} />
        {axes?.map((axis) => (
          <Range key={axis.tag} label={axis.name} value={values[axis.tag] ?? axis.default}
            min={axis.min} max={axis.max} step={axis.max - axis.min <= 50 ? 0.01 : 1}
            onChange={(value) => setValues((current) => ({ ...current, [axis.tag]: value }))} />
        ))}
        <Button size="2" {...neutralButton} onClick={reset}><RotateCcw /> Reset settings</Button>
      </aside>
      <div className={styles.paper}>
        {failed ? <Text color="gray">Could not preview {font.source}.</Text> : (
          <textarea aria-label="Try your own text" spellcheck={false} dir="auto" value={text}
            placeholder="Type or paste your text…" onInput={(event) => setText(event.currentTarget.value)}
            style={{ fontFamily: family, fontSize: size, lineHeight: leading, fontVariationSettings: settings }} />
        )}
      </div>
    </div>
  );
}
