import { Badge, Flex, SegmentedControl, Text } from "@radix-ui/themes";
import { useState } from "preact/hooks";
import { WEIGHT_STOPS, weightLabel, type Axis, type FontEntry, type FontMeta } from "../../font/src/fonts";
import styles from "./App.module.css";

type CompareMode = "both" | "real" | "artificial";

interface WeightsViewProps {
  family: string;
  familyFaces: FontEntry[];
  realFamily: string;
  realFamilyReady: boolean;
  selectedFont: FontEntry;
  selectedWeight: number;
  selectedItalic: boolean;
  meta: FontMeta | null;
  wghtAxis?: Axis;
  synthItalic: boolean;
  sample: string;
  fontSize: number;
  variationSettings?: string;
  onInspect: (weight: number, synthetic: boolean) => void;
}

export function WeightsView({
  family,
  familyFaces,
  realFamily,
  realFamilyReady,
  selectedFont,
  selectedWeight,
  selectedItalic,
  meta,
  wghtAxis,
  synthItalic,
  sample,
  fontSize,
  variationSettings,
  onInspect,
}: WeightsViewProps) {
  const [mode, setMode] = useState<CompareMode>("both");
  const isVariableWeight = Boolean(wghtAxis);
  const displaySample = sample.trim() || "Aa Bb Cc — The quick brown fox 0123";
  const sameSlantFaces = familyFaces.filter((face) => (face.italic ?? false) === selectedItalic);
  const realMap = new Map<number, FontEntry>();
  for (const face of sameSlantFaces) {
    const w = Math.round((face.weight ?? 400) / 100) * 100;
    if (!realMap.has(w)) realMap.set(w, face);
  }

  function realStatus(stop: number): { label: string; kind: "native" | "variable" | "fallback" } {
    if (wghtAxis && stop >= wghtAxis.min && stop <= wghtAxis.max) {
      return { label: `wght ${stop}`, kind: "variable" };
    }
    const exact = realMap.get(stop);
    if (exact) return { label: exact.style, kind: "native" };
    const candidates = sameSlantFaces.length ? sameSlantFaces : [selectedFont];
    let best = candidates[0];
    let bestDist = Infinity;
    for (const face of candidates) {
      const dist = Math.abs((face.weight ?? 400) - stop);
      if (dist < bestDist) {
        best = face;
        bestDist = dist;
      }
    }
    return { label: `uses ${best.weight ?? 400}`, kind: "fallback" };
  }

  function artificialStatus(stop: number): { label: string; kind: "synth" | "native" | "variable" | "same" } {
    if (wghtAxis && stop >= wghtAxis.min && stop <= wghtAxis.max) {
      return { label: "Variable axis", kind: "variable" };
    }
    if (stop === Math.round(selectedWeight / 100) * 100) {
      return { label: synthItalic && !selectedItalic ? "Fake italic" : "Actual face", kind: "native" };
    }
    if (stop >= 600 && selectedWeight <= 500) {
      return { label: synthItalic && !selectedItalic ? "Fake bold + italic" : "Artificial bold", kind: "synth" };
    }
    return { label: `Same as ${selectedWeight}`, kind: "same" };
  }

  const effectiveRealFamily = isVariableWeight ? family : realFamilyReady ? realFamily : family;
  const clampedSize = Math.min(Math.max(fontSize, 16), 72);

  return (
    <div className={styles.pane}>
      <Flex align="center" justify="between" gap="3" wrap="wrap" className={styles.paneHeader}>
        <Flex direction="column" gap="1">
          <Text size="2" color="gray">
            {isVariableWeight && wghtAxis
              ? `Variable weight axis (${wghtAxis.min}–${wghtAxis.max}). Browser cannot faux-bold a variable wght axis.`
              : `Real weights from ${familyFaces.length === 1 ? "1 face" : `${familyFaces.length} faces`} vs. browser-synthesized weights from ${selectedFont.style} (${selectedWeight}).`}
          </Text>
          {!isVariableWeight && selectedWeight > 500 && (
            <Text size="1" color="amber">
              Selected face is already {selectedWeight}; switch Style to Regular (400) to see artificial bold.
            </Text>
          )}
        </Flex>
        <SegmentedControl.Root size="1" value={mode} onValueChange={(value) => setMode(value as CompareMode)}>
          <SegmentedControl.Item value="both">Side by side</SegmentedControl.Item>
          <SegmentedControl.Item value="real">Real</SegmentedControl.Item>
          <SegmentedControl.Item value="artificial">Artificial</SegmentedControl.Item>
        </SegmentedControl.Root>
      </Flex>

      {meta && meta.namedVariations.length > 0 && (
        <Flex gap="2" wrap="wrap" align="center" className={styles.instances}>
          <Text size="1" color="gray">Named instances:</Text>
          {meta.namedVariations.map((inst) => (
            <Badge key={inst.name} size="1" variant="soft" color="gray">
              {inst.name}{inst.settings.wght !== undefined ? ` (${inst.settings.wght})` : ""}
            </Badge>
          ))}
        </Flex>
      )}

      <div className={styles.weightList} data-mode={mode}>
        <div className={styles.weightColsHeader}>
          <Text size="1" color="gray">Weight</Text>
          {mode !== "artificial" && <Text size="1" color="gray">Real (font-synthesis: none)</Text>}
          {mode !== "real" && <Text size="1" color="gray">Artificial (single face: {selectedFont.style})</Text>}
        </div>

        {WEIGHT_STOPS.map((stop) => {
          const rStatus = realStatus(stop);
          const aStatus = artificialStatus(stop);
          return (
            <div key={stop} className={styles.weightRow}>
              <div className={styles.weightMeta}>
                <Text size="3" weight="medium">{stop}</Text>
                <Text size="1" color="gray">{weightLabel(stop)}</Text>
              </div>

              {mode !== "artificial" && (
                <button
                  type="button"
                  className={styles.weightCell}
                  onClick={() => onInspect(stop, false)}
                  title={`Inspect ${stop} ${weightLabel(stop)}`}
                >
                  <span
                    className={styles.weightSample}
                    dir="auto"
                    style={{
                      fontFamily: effectiveRealFamily,
                      fontSize: clampedSize,
                      fontWeight: stop,
                      fontStyle: selectedItalic ? "italic" : "normal",
                      fontSynthesis: "none",
                      fontVariationSettings: variationSettings,
                    }}
                  >
                    {displaySample}
                  </span>
                  <Badge
                    size="1"
                    variant="soft"
                    color={rStatus.kind === "native" ? "green" : rStatus.kind === "variable" ? "indigo" : "gray"}
                  >
                    {rStatus.label}
                  </Badge>
                </button>
              )}

              {mode !== "real" && (
                <button
                  type="button"
                  className={styles.weightCell}
                  onClick={() => onInspect(stop, true)}
                  title={`Inspect artificial ${stop} ${weightLabel(stop)}`}
                >
                  <span
                    className={styles.weightSample}
                    dir="auto"
                    style={{
                      fontFamily: family,
                      fontSize: clampedSize,
                      fontWeight: stop,
                      fontStyle: selectedItalic || synthItalic ? "italic" : "normal",
                      fontSynthesisWeight: "auto",
                      fontSynthesisStyle: synthItalic ? "auto" : "none",
                      fontVariationSettings: variationSettings,
                    }}
                  >
                    {displaySample}
                  </span>
                  <Badge
                    size="1"
                    variant="soft"
                    color={aStatus.kind === "synth" ? "amber" : aStatus.kind === "native" ? "green" : aStatus.kind === "variable" ? "indigo" : "gray"}
                  >
                    {aStatus.label}
                  </Badge>
                </button>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
}
