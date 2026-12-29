import { Button, Card, Flex, Heading, SegmentedControl, Select, Switch, Text } from "@radix-ui/themes";
import type { Font as FontkitFont } from "fontkit";
import { ChevronRight, RotateCcw } from "lucide-preact";
import { useEffect, useId, useRef, useState } from "preact/hooks";
import {
  isItalicStyle,
  loadFace,
  loadFamilyFaces,
  styleToWeight,
  weightLabel,
  type Axis,
  type Family,
  type FontEntry,
  type FontMeta,
} from "../../font/src/fonts";
import { SPECIMEN_SETS } from "../../font/src/unicode";
import VariableProximity from "../bits/VariableProximity";
import { neutralButton } from "../controlStyles";
import { CharactersView } from "./CharactersView";
import { WeightsView } from "./WeightsView";
import { ZoomView } from "./ZoomView";
import styles from "./App.module.css";

function useFace(font: FontEntry, detail = false) {
  const element = useRef<HTMLDivElement>(null);
  const family = `md-font-${useId()}`;
  const [axes, setAxes] = useState<Axis[] | null>(null);
  const [meta, setMeta] = useState<FontMeta | null>(null);
  const [outlineFont, setOutlineFont] = useState<FontkitFont | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    setFailed(false);
    setAxes(null);
    setMeta(null);
    setOutlineFont(null);
    let active = true;
    let loaded: FontFace | undefined;
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting) return;
      observer.disconnect();
      void loadFace(font, family, detail).then(({ face, axes, meta, outlineFont }) => {
        if (!active) return;
        document.fonts.add(face);
        loaded = face;
        setAxes(axes);
        setMeta(meta ?? null);
        setOutlineFont(outlineFont ?? null);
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

  return { element, family: `"${family}", sans-serif`, axes, meta, outlineFont, failed };
}

function useFamilyFaces(faces: FontEntry[], italic: boolean, enabled: boolean) {
  const family = `md-font-family-${useId()}`;
  const [ready, setReady] = useState(false);

  useEffect(() => {
    if (!enabled) {
      setReady(false);
      return;
    }
    let active = true;
    let added: FontFace[] = [];
    setReady(false);
    void loadFamilyFaces(faces, family, italic).then((loaded) => {
      if (!active) return;
      for (const item of loaded) {
        document.fonts.add(item.face);
      }
      added = loaded.map((item) => item.face);
      setReady(added.length > 0);
    }).catch(() => {
      if (active) setReady(false);
    });
    return () => {
      active = false;
      for (const face of added) document.fonts.delete(face);
    };
  }, [faces, family, italic, enabled]);

  return { family: `"${family}", sans-serif`, ready };
}

interface RangeProps {
  label: string;
  value: number;
  min: number;
  max: number;
  step?: number;
  unit?: string;
  hint?: string;
  onChange: (value: number) => void;
}

export function Range({ label, value, min, max, step = 1, unit, hint, onChange }: RangeProps) {
  return (
    <div className={styles.range}>
      <Flex justify="between" align="baseline" gap="2">
        <Text size="2" weight="medium">{label}</Text>
        <Text asChild size="2" color="indigo">
          <output>{hint ?? `${Number(value.toFixed(2))}${unit ?? ""}`}</output>
        </Text>
      </Flex>
      <input type="range" aria-label={label} value={value} min={min} max={max} step={step}
        style={{ "--fill": `${100 * (value - min) / (max - min)}%` }}
        onInput={(event) => onChange(event.currentTarget.valueAsNumber)} />
    </div>
  );
}

export function FamilyCard({ group, text, weight, synthWeight, onOpen }: {
  group: Family; text: string; weight: number | null; synthWeight: boolean; onOpen: () => void;
}) {
  const font = group.faces[0];
  const { element, family, axes, failed } = useFace(font);
  const count = group.faces.length;
  const effectiveWeight = weight ?? font.weight ?? styleToWeight(font.style);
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
            {axes && (
              <span
                dir="auto"
                style={{
                  fontFamily: family,
                  fontWeight: effectiveWeight,
                  fontSynthesisWeight: synthWeight ? "auto" : "none",
                }}
              >
                {text}
              </span>
            )}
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

/** The family's name in its own font, with the letters near the pointer at the other end of its weights. */
function VariableName({ name, family, axis }: { name: string; family: string; axis: Axis }) {
  const far = axis.max > axis.default ? axis.max : axis.min;
  return (
    <VariableProximity
      label={name}
      radius={90}
      fromFontVariationSettings={`'wght' ${axis.default}`}
      toFontVariationSettings={`'wght' ${far}`}
      style={{ fontFamily: family }}
    />
  );
}

type DetailTab = "type" | "weights" | "abc" | "chars";

export function FamilyView({
  group,
  text,
  setText,
  initialWeight,
  initialSynthWeight,
}: {
  group: Family;
  text: string;
  setText: (text: string) => void;
  initialWeight: number | null;
  initialSynthWeight: boolean;
}) {
  const [font, setFont] = useState(group.faces[0]);
  const [tab, setTab] = useState<DetailTab>("type");
  const [size, setSize] = useState(36);
  const [leading, setLeading] = useState(1.4);
  const [tracking, setTracking] = useState(0);
  const [weight, setWeight] = useState<number>(initialWeight ?? font.weight ?? styleToWeight(font.style));
  const [synthWeight, setSynthWeight] = useState(initialSynthWeight);
  const [synthItalic, setSynthItalic] = useState(false);
  const [values, setValues] = useState<Record<string, number>>({});
  const [zoomText, setZoomText] = useState<string>(SPECIMEN_SETS[0].text);
  const [zoomSize, setZoomSize] = useState(140);

  const { element, family, axes, meta, outlineFont, failed } = useFace(font, true);
  const selectedWeight = meta?.weightClass ?? font.weight ?? styleToWeight(font.style);
  const selectedItalic = meta ? meta.italic || meta.oblique : font.italic ?? isItalicStyle(font.style);
  const wghtAxis = axes?.find((axis) => axis.tag === "wght");
  const otherAxes = axes?.filter((axis) => axis.tag !== "wght") ?? [];
  const realFamilyHook = useFamilyFaces(group.faces, selectedItalic, group.faces.length > 1 && !wghtAxis);
  const realFamily = wghtAxis || !realFamilyHook.ready ? family : realFamilyHook.family;

  function reset() {
    setValues({});
    setSize(36);
    setLeading(1.4);
    setTracking(0);
    setWeight(selectedWeight);
    setSynthWeight(false);
    setSynthItalic(false);
  }

  const variationEntries = otherAxes
    .filter((axis) => values[axis.tag] !== undefined)
    .map((axis) => `"${axis.tag}" ${values[axis.tag]}`);
  const variationSettings = variationEntries.length ? variationEntries.join(", ") : undefined;

  const isSynthesizingBold = !wghtAxis && synthWeight && weight >= 600 && selectedWeight <= 500;
  const activeWeightFamily = synthWeight || wghtAxis ? family : realFamily;
  const activeStyle = selectedItalic || synthItalic ? "italic" : "normal";
  const charCount = meta?.characters.total;
  // Symbol fonts cannot write their own name, and letters of joined scripts cannot be split up.
  const writesName = /^[ -~]+$/.test(group.name)
    && [...group.name].every((letter) => outlineFont?.hasGlyphForCodePoint(letter.codePointAt(0)!));

  return (
    <div ref={element} className={styles.detail}>
      <aside className={styles.options}>
        <Flex direction="column" gap="1">
          <Heading as="h2" size="6">
            {wghtAxis && writesName ? <VariableName name={group.name} family={family} axis={wghtAxis} /> : group.name}
          </Heading>
          {meta && (
            <Text size="1" color="gray">
              {meta.format} · {meta.weightClass} {weightLabel(meta.weightClass)}
              {selectedItalic ? " Italic" : ""}
              {wghtAxis ? " · Variable" : ""}
            </Text>
          )}
        </Flex>

        {group.faces.length === 1 ? <Text color="gray" size="2">{font.style}</Text> : (
          <Flex direction="column" gap="2">
            <Text size="2" color="gray">Style</Text>
            <Select.Root value={font.id} onValueChange={(id) => {
              const next = group.faces.find((face) => face.id === id)!;
              setFont(next);
              setValues({});
              setWeight(next.weight ?? styleToWeight(next.style));
            }}>
              <Select.Trigger aria-label="Style" />
              <Select.Content>
                {group.faces.map((face) => (
                  <Select.Item key={face.id} value={face.id} title={face.source}>
                    {face.style}{face.weight ? ` (${face.weight})` : ""}
                  </Select.Item>
                ))}
              </Select.Content>
            </Select.Root>
          </Flex>
        )}

        <Range
          label="Weight"
          min={wghtAxis ? wghtAxis.min : 100}
          max={wghtAxis ? wghtAxis.max : 900}
          step={wghtAxis ? 1 : 100}
          value={weight}
          hint={`${weight} ${weightLabel(weight)}`}
          onChange={setWeight}
        />

        <Flex direction="column" gap="2" className={styles.synthBox}>
          <Text as="label" size="2">
            <Flex align="center" justify="between" gap="2">
              Artificial weight
              <Switch size="1" checked={synthWeight} onCheckedChange={setSynthWeight} />
            </Flex>
          </Text>
          <Text as="label" size="2">
            <Flex align="center" justify="between" gap="2">
              Artificial italic
              <Switch size="1" checked={synthItalic} onCheckedChange={setSynthItalic} />
            </Flex>
          </Text>
          {isSynthesizingBold && (
            <Text size="1" color="amber">
              Browser faux-bold active (from {selectedWeight})
            </Text>
          )}
          {wghtAxis && synthWeight && (
            <Text size="1" color="gray">
              Uses real wght axis ({wghtAxis.min}–{wghtAxis.max})
            </Text>
          )}
        </Flex>

        {tab !== "abc" && tab !== "chars" && (
          <Range label="Size" min={10} max={240} value={size} unit=" px" onChange={setSize} />
        )}
        {tab === "type" && (
          <Range label="Line height" min={0.8} max={2.4} step={0.05} value={leading} onChange={setLeading} />
        )}
        {(tab === "type" || tab === "abc") && (
          <Range label="Letter spacing" min={-0.1} max={0.3} step={0.01} value={tracking} unit=" em" onChange={setTracking} />
        )}
        {otherAxes.map((axis) => (
          <Range key={axis.tag} label={axis.name} value={values[axis.tag] ?? axis.default}
            min={axis.min} max={axis.max} step={axis.max - axis.min <= 50 ? 0.01 : 1}
            onChange={(value) => setValues((current) => ({ ...current, [axis.tag]: value }))} />
        ))}
        <Button size="2" {...neutralButton} onClick={reset}><RotateCcw /> Reset settings</Button>
      </aside>

      <div className={styles.workspace}>
        <div className={styles.tabBar}>
          <SegmentedControl.Root size="2" value={tab} onValueChange={(value) => setTab(value as DetailTab)}>
            <SegmentedControl.Item value="type">Type</SegmentedControl.Item>
            <SegmentedControl.Item value="weights">Weights</SegmentedControl.Item>
            <SegmentedControl.Item value="abc">Inspect</SegmentedControl.Item>
            <SegmentedControl.Item value="chars">
              {charCount !== undefined ? `Characters (${charCount.toLocaleString()})` : "Characters"}
            </SegmentedControl.Item>
          </SegmentedControl.Root>
        </div>

        {failed ? (
          <div className={styles.paper}>
            <Text color="gray" style={{ padding: "32px", display: "block" }}>
              Could not preview {font.source}.
            </Text>
          </div>
        ) : tab === "type" ? (
          <div className={styles.paper}>
            <textarea
              aria-label="Try your own text"
              spellcheck={false}
              dir="auto"
              value={text}
              placeholder="Type or paste your text…"
              onInput={(event) => setText(event.currentTarget.value)}
              style={{
                fontFamily: activeWeightFamily,
                fontSize: size,
                lineHeight: leading,
                letterSpacing: `${tracking}em`,
                fontWeight: weight,
                fontStyle: activeStyle,
                fontSynthesisWeight: synthWeight ? "auto" : "none",
                fontSynthesisStyle: synthItalic ? "auto" : "none",
                fontVariationSettings: variationSettings,
              }}
            />
          </div>
        ) : tab === "weights" ? (
          <WeightsView
            family={family}
            familyFaces={group.faces}
            realFamily={realFamily}
            realFamilyReady={realFamilyHook.ready}
            selectedFont={font}
            selectedWeight={selectedWeight}
            selectedItalic={selectedItalic}
            meta={meta}
            wghtAxis={wghtAxis}
            synthItalic={synthItalic}
            sample={text.split("\n")[0] || ""}
            fontSize={size}
            variationSettings={variationSettings}
            onInspect={(nextWeight, nextSynth) => {
              setWeight(nextWeight);
              setSynthWeight(nextSynth);
              setTab("abc");
            }}
          />
        ) : tab === "abc" ? (
          <ZoomView
            family={family}
            realFamily={realFamily}
            meta={meta}
            outlineFont={outlineFont}
            weight={weight}
            italic={selectedItalic}
            synthWeight={synthWeight}
            synthItalic={synthItalic}
            letterSpacing={tracking}
            variationValues={wghtAxis ? { ...values, wght: weight } : values}
            variationSettings={variationSettings}
            zoomText={zoomText}
            setZoomText={setZoomText}
            zoomSize={zoomSize}
            setZoomSize={setZoomSize}
          />
        ) : (
          <CharactersView
            family={family}
            meta={meta}
            weight={weight}
            italic={selectedItalic}
            synthWeight={synthWeight}
            synthItalic={synthItalic}
            variationSettings={variationSettings}
            onZoomChar={(ch) => {
              setZoomText(ch);
              setZoomSize(280);
              setTab("abc");
            }}
          />
        )}
      </div>
    </div>
  );
}
