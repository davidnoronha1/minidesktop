import { Button, Flex, SegmentedControl, Switch, Text, TextField } from "@radix-ui/themes";
import type { Font as FontkitFont } from "fontkit";
import { ArrowLeft } from "lucide-preact";
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks";
import { layoutVectorText, type FontMeta, type VectorOutline } from "../../font/src/fonts";
import { DEFAULT_CUSTOM_TEXT, formatCodePoint, SPECIMEN_SETS } from "../../font/src/unicode";
import { neutralButton } from "../controlStyles";
import { Range } from "./Specimen";
import styles from "./App.module.css";

interface ZoomViewProps {
  family: string;
  realFamily: string;
  meta: FontMeta | null;
  outlineFont: FontkitFont | null;
  weight: number;
  italic: boolean;
  synthWeight: boolean;
  synthItalic: boolean;
  letterSpacing: number;
  variationValues: Record<string, number>;
  variationSettings?: string;
  zoomText: string;
  setZoomText: (text: string) => void;
  zoomSize: number;
  setZoomSize: (size: number) => void;
}

interface GuideLine {
  key: string;
  label: string;
  y: number;
  color: string;
  dashed?: boolean;
  showLabel: boolean;
}

function buildGuides(
  metrics: FontMeta["metrics"],
  fontSize: number,
  baseline: number
): GuideLine[] {
  const scale = fontSize / metrics.unitsPerEm;
  const raw: Omit<GuideLine, "showLabel">[] = [
    { key: "ascent", label: `Ascent ${metrics.ascent}`, y: baseline - metrics.ascent * scale, color: "rgba(164, 181, 255, 0.32)", dashed: true },
    { key: "cap", label: `Cap ${metrics.capHeight}`, y: baseline - metrics.capHeight * scale, color: "rgba(125, 211, 252, 0.5)" },
    { key: "xh", label: `x-height ${metrics.xHeight}`, y: baseline - metrics.xHeight * scale, color: "rgba(134, 239, 172, 0.45)" },
    { key: "base", label: "Baseline", y: baseline, color: "rgba(252, 165, 165, 0.6)" },
    { key: "desc", label: `Descent ${metrics.descent}`, y: baseline + Math.abs(metrics.descent) * scale, color: "rgba(164, 181, 255, 0.32)", dashed: true },
  ];

  // Skip overlapping guide labels at smaller zoom sizes, prioritizing baseline, cap, x-height.
  const priority = ["base", "cap", "xh", "desc", "ascent"];
  const placed: number[] = [];
  const visible = new Set<string>();
  for (const key of priority) {
    const line = raw.find((item) => item.key === key);
    if (!line) continue;
    if (placed.every((y) => Math.abs(line.y - y) >= 16)) {
      placed.push(line.y);
      visible.add(key);
    }
  }
  return raw.map((line) => ({ ...line, showLabel: visible.has(line.key) }));
}

function VectorBand({
  outline,
  fontSize,
  metrics,
  showGuides,
  caption,
  tone,
}: {
  outline: VectorOutline;
  fontSize: number;
  metrics?: FontMeta["metrics"];
  showGuides: boolean;
  caption?: string;
  tone?: "real" | "artificial";
}) {
  const scale = fontSize / outline.unitsPerEm;
  const topPad = 28;
  const bottomPad = 28;
  const desc = Math.abs(outline.descent);
  const svgWidth = Math.max(outline.width * scale, fontSize * 0.4);
  const svgHeight = (outline.ascent + desc) * scale;
  const baseline = topPad + outline.ascent * scale;
  const unit = outline.unitsPerEm / fontSize; // 1 screen px in font units
  const showPoints = fontSize >= 64 && outline.onCurve.length <= 1600;
  const showHandles = fontSize >= 96 && outline.handles.length <= 1600;

  const guides = showGuides && metrics && metrics.unitsPerEm > 0
    ? buildGuides(metrics, fontSize, baseline)
    : [];

  return (
    <div className={styles.zoomBand}>
      {caption && (
        <div className={styles.zoomCaption} data-tone={tone}>
          {caption}
        </div>
      )}
      <div className={styles.zoomScroll}>
        <div
          className={styles.zoomCanvas}
          style={{ paddingTop: topPad, paddingBottom: bottomPad }}
        >
          {guides.map((guide) => (
            <div
              key={guide.key}
              className={styles.metricLine}
              style={{
                top: guide.y,
                borderTopColor: guide.color,
                borderTopStyle: guide.dashed ? "dashed" : "solid",
              }}
            >
              {guide.showLabel && (
                <span className={styles.metricLabel} style={{ color: guide.color }}>
                  {guide.label}
                </span>
              )}
            </div>
          ))}
          <svg
            className={styles.vectorSvg}
            width={svgWidth}
            height={svgHeight}
            viewBox={`0 ${-outline.ascent} ${outline.width} ${outline.ascent + desc}`}
            overflow="visible"
            aria-label="Vector glyph outline"
          >
            {outline.advances.map((x, idx) => (
              <line
                key={idx}
                x1={x}
                y1={-outline.ascent}
                x2={x}
                y2={desc}
                stroke="rgba(181, 181, 203, 0.14)"
                strokeWidth={unit}
                strokeDasharray={`${3 * unit} ${3 * unit}`}
              />
            ))}
            <path
              d={outline.pathD}
              fill="rgba(239, 239, 247, 0.08)"
              stroke="#a4b5ff"
              strokeWidth={1.35 * unit}
              strokeLinejoin="round"
            />
            {showHandles && outline.handles.map((seg, idx) => (
              <line
                key={idx}
                x1={seg.x1}
                y1={seg.y1}
                x2={seg.x2}
                y2={seg.y2}
                stroke="rgba(125, 211, 252, 0.45)"
                strokeWidth={unit}
              />
            ))}
            {showPoints && outline.offCurve.map((pt, idx) => (
              <circle
                key={`c-${idx}`}
                cx={pt.x}
                cy={pt.y}
                r={2.5 * unit}
                fill="#12121b"
                stroke="#7dd3fc"
                strokeWidth={1.25 * unit}
              />
            ))}
            {showPoints && outline.onCurve.map((pt, idx) => {
              const half = 2.6 * unit;
              return (
                <rect
                  key={`a-${idx}`}
                  x={pt.x - half}
                  y={pt.y - half}
                  width={half * 2}
                  height={half * 2}
                  fill="#efeff7"
                  stroke="#a4b5ff"
                  strokeWidth={unit}
                />
              );
            })}
          </svg>
        </div>
      </div>
    </div>
  );
}

function MetricBand({
  text,
  fontFamily,
  fontSize,
  fontWeight,
  fontStyle,
  fontSynthesisWeight,
  fontSynthesisStyle,
  letterSpacing,
  fontVariationSettings,
  metrics,
  showGuides,
  caption,
  tone,
}: {
  text: string;
  fontFamily: string;
  fontSize: number;
  fontWeight: number;
  fontStyle: "normal" | "italic";
  fontSynthesisWeight: "auto" | "none";
  fontSynthesisStyle: "auto" | "none";
  letterSpacing: number;
  fontVariationSettings?: string;
  metrics?: FontMeta["metrics"];
  showGuides: boolean;
  caption?: string;
  tone?: "real" | "artificial";
}) {
  const boxRef = useRef<HTMLDivElement>(null);
  const probeRef = useRef<HTMLSpanElement>(null);
  const [baseline, setBaseline] = useState<number | null>(null);

  useLayoutEffect(() => {
    const box = boxRef.current;
    const probe = probeRef.current;
    if (!box || !probe) return;
    const boxRect = box.getBoundingClientRect();
    const probeRect = probe.getBoundingClientRect();
    setBaseline(probeRect.bottom - boxRect.top);
  }, [text, fontFamily, fontSize, fontWeight, fontStyle, letterSpacing, fontVariationSettings, showGuides]);

  const guides = showGuides && metrics && baseline !== null && metrics.unitsPerEm > 0
    ? buildGuides(metrics, fontSize, baseline)
    : [];

  return (
    <div className={styles.zoomBand}>
      {caption && (
        <div className={styles.zoomCaption} data-tone={tone}>
          {caption}
        </div>
      )}
      <div className={styles.zoomScroll}>
        <div className={styles.zoomCanvas} ref={boxRef}>
          {guides.map((guide) => (
            <div
              key={guide.key}
              className={styles.metricLine}
              style={{
                top: guide.y,
                borderTopColor: guide.color,
                borderTopStyle: guide.dashed ? "dashed" : "solid",
              }}
            >
              {guide.showLabel && (
                <span className={styles.metricLabel} style={{ color: guide.color }}>
                  {guide.label}
                </span>
              )}
            </div>
          ))}
          <div
            className={styles.zoomText}
            dir="auto"
            style={{
              fontFamily,
              fontSize,
              fontWeight,
              fontStyle,
              fontSynthesisWeight,
              fontSynthesisStyle,
              letterSpacing: `${letterSpacing}em`,
              fontVariationSettings,
            }}
          >
            <span ref={probeRef} className={styles.baselineProbe} aria-hidden="true" />
            {text || " "}
          </div>
        </div>
      </div>
    </div>
  );
}

export function ZoomView({
  family,
  realFamily,
  meta,
  outlineFont,
  weight,
  italic,
  synthWeight,
  synthItalic,
  letterSpacing,
  variationValues,
  variationSettings,
  zoomText,
  setZoomText,
  zoomSize,
  setZoomSize,
}: ZoomViewProps) {
  const [showGuides, setShowGuides] = useState(true);
  const [showVectors, setShowVectors] = useState(false);
  const [compare, setCompare] = useState(false);
  const [activePreset, setActivePreset] = useState<string>(() => {
    const match = SPECIMEN_SETS.find((p) => p.text === zoomText);
    return match ? match.id : "custom";
  });
  const stageRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const match = SPECIMEN_SETS.find((p) => p.text === zoomText);
    if (match) setActivePreset(match.id);
    else setActivePreset("custom");
  }, [zoomText]);

  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    function onWheel(event: WheelEvent) {
      if (!event.ctrlKey && !event.metaKey) return;
      event.preventDefault();
      const factor = event.deltaY < 0 ? 1.12 : 1 / 1.12;
      setZoomSize(Math.round(Math.min(480, Math.max(24, zoomSize * factor))));
    }
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [zoomSize, setZoomSize]);

  const outline = useMemo(() => {
    if (!outlineFont || meta?.isColorFont) return null;
    const result = layoutVectorText(outlineFont, zoomText, letterSpacing, variationValues);
    return result && result.pathD.length > 0 ? result : null;
  }, [outlineFont, meta?.isColorFont, zoomText, letterSpacing, variationValues]);

  const vectorsAvailable = Boolean(outline);
  const vectorsActive = showVectors && vectorsAvailable;

  const chars = Array.from(zoomText);
  const isSingle = chars.length === 1;
  const singleCp = isSingle ? chars[0].codePointAt(0) : undefined;
  const fontStyle = italic || synthItalic ? "italic" : "normal";

  const presetDef = SPECIMEN_SETS.find((p) => p.id === activePreset);
  const stripSource = presetDef ? presetDef.text : SPECIMEN_SETS[0].text;

  function selectPreset(id: string) {
    setActivePreset(id);
    if (id === "custom") {
      if (SPECIMEN_SETS.some((p) => p.text === zoomText) || !zoomText.trim()) {
        setZoomText(DEFAULT_CUSTOM_TEXT);
        if (zoomSize > 180) setZoomSize(120);
      }
      return;
    }
    const preset = SPECIMEN_SETS.find((p) => p.id === id);
    if (preset) {
      setZoomText(preset.text);
      if (zoomSize > 180) setZoomSize(120);
    }
  }

  return (
    <div className={styles.pane}>
      <div className={styles.toolbar}>
        <Flex align="center" gap="3" wrap="wrap">
          <SegmentedControl.Root size="1" value={activePreset} onValueChange={selectPreset}>
            {SPECIMEN_SETS.map((preset) => (
              <SegmentedControl.Item key={preset.id} value={preset.id}>
                {preset.label}
              </SegmentedControl.Item>
            ))}
            <SegmentedControl.Item value="custom">Custom</SegmentedControl.Item>
          </SegmentedControl.Root>

          {activePreset === "custom" && (
            <TextField.Root
              size="1"
              aria-label="Custom zoom text"
              placeholder="Type letters or paste a glyph…"
              value={zoomText}
              onInput={(event) => setZoomText(event.currentTarget.value)}
              className={styles.zoomInput}
            />
          )}
        </Flex>

        <Flex align="center" gap="4" wrap="wrap" className={styles.toolbarEnd}>
          <div className={styles.inlineSlider}>
            <Range label="Zoom" min={24} max={480} step={2} value={zoomSize} unit=" px" onChange={setZoomSize} />
          </div>
          <Text as="label" size="1" color="gray">
            <Flex align="center" gap="2">
              <Switch size="1" checked={showGuides} onCheckedChange={setShowGuides} />
              Guides
            </Flex>
          </Text>
          <Text as="label" size="1" color="gray" title={vectorsAvailable ? "Show glyph vector outlines & control points" : "No vector outlines available for this font or glyph"}>
            <Flex align="center" gap="2" style={{ opacity: vectorsAvailable ? 1 : 0.45 }}>
              <Switch
                size="1"
                disabled={!vectorsAvailable}
                checked={vectorsActive}
                onCheckedChange={setShowVectors}
              />
              Vectors
            </Flex>
          </Text>
          <Text as="label" size="1" color="gray">
            <Flex align="center" gap="2">
              <Switch size="1" checked={compare} onCheckedChange={setCompare} />
              Compare
            </Flex>
          </Text>
        </Flex>
      </div>

      <div ref={stageRef} className={styles.zoomStage} data-compare={compare}>
        {compare ? (
          <>
            {vectorsActive && outline ? (
              <VectorBand
                outline={outline}
                fontSize={zoomSize}
                metrics={meta?.metrics}
                showGuides={showGuides}
                caption={`Real vectors · ${outline.contours} contours`}
                tone="real"
              />
            ) : (
              <MetricBand
                text={zoomText}
                fontFamily={realFamily}
                fontSize={zoomSize}
                fontWeight={weight}
                fontStyle={italic ? "italic" : "normal"}
                fontSynthesisWeight="none"
                fontSynthesisStyle="none"
                letterSpacing={letterSpacing}
                fontVariationSettings={variationSettings}
                metrics={meta?.metrics}
                showGuides={showGuides}
                caption={`Real · ${weight}`}
                tone="real"
              />
            )}
            <MetricBand
              text={zoomText}
              fontFamily={family}
              fontSize={zoomSize}
              fontWeight={weight}
              fontStyle={fontStyle}
              fontSynthesisWeight="auto"
              fontSynthesisStyle={synthItalic ? "auto" : "none"}
              letterSpacing={letterSpacing}
              fontVariationSettings={variationSettings}
              metrics={meta?.metrics}
              showGuides={showGuides}
              caption={`Artificial · ${weight}${synthItalic ? " + italic" : ""}`}
              tone="artificial"
            />
          </>
        ) : vectorsActive && outline ? (
          <VectorBand
            outline={outline}
            fontSize={zoomSize}
            metrics={meta?.metrics}
            showGuides={showGuides}
            caption={synthWeight ? "Native outline (browser faux-bold has no vector path)" : undefined}
            tone={synthWeight ? "artificial" : undefined}
          />
        ) : (
          <MetricBand
            text={zoomText}
            fontFamily={synthWeight ? family : realFamily}
            fontSize={zoomSize}
            fontWeight={weight}
            fontStyle={fontStyle}
            fontSynthesisWeight={synthWeight ? "auto" : "none"}
            fontSynthesisStyle={synthItalic ? "auto" : "none"}
            letterSpacing={letterSpacing}
            fontVariationSettings={variationSettings}
            metrics={meta?.metrics}
            showGuides={showGuides}
          />
        )}
      </div>

      <div className={styles.zoomFooter}>
        {isSingle && singleCp !== undefined ? (
          <Flex align="center" justify="between" gap="3" wrap="wrap" style={{ width: "100%" }}>
            <Flex align="center" gap="3" wrap="wrap">
              <Text size="2" weight="medium">{formatCodePoint(singleCp)}</Text>
              <Text size="1" color="gray">Decimal {singleCp}</Text>
              {meta?.metrics && (
                <Text size="1" color="gray">UPM {meta.metrics.unitsPerEm}</Text>
              )}
              {vectorsActive && outline && (
                <Flex align="center" gap="3" className={styles.vectorLegend}>
                  <Text size="1" color="gray">
                    {outline.contours} {outline.contours === 1 ? "contour" : "contours"}
                  </Text>
                  <Text size="1" color="gray">
                    <span className={styles.dotAnchor} aria-hidden="true" /> {outline.onCurve.length} on-curve
                  </Text>
                  <Text size="1" color="gray">
                    <span className={styles.dotControl} aria-hidden="true" /> {outline.offCurve.length} control
                  </Text>
                  <Text size="1" color="gray">adv {Math.round(outline.width)}</Text>
                </Flex>
              )}
            </Flex>
            <Button size="1" {...neutralButton} onClick={() => selectPreset("upper")}>
              <ArrowLeft size={13} /> Back to ABC
            </Button>
          </Flex>
        ) : (
          <Flex align="center" justify="between" gap="3" style={{ width: "100%" }}>
            <div className={styles.letterStrip}>
              {Array.from(stripSource).map((ch) => (
                <button
                  key={ch}
                  type="button"
                  className={styles.stripChar}
                  data-active={zoomText === ch}
                  title={`Zoom into ${ch}`}
                  style={{
                    fontFamily: synthWeight ? family : realFamily,
                    fontWeight: weight,
                    fontStyle,
                    fontSynthesisWeight: synthWeight ? "auto" : "none",
                    fontSynthesisStyle: synthItalic ? "auto" : "none",
                  }}
                  onClick={() => {
                    setZoomText(ch);
                    setZoomSize(Math.max(zoomSize, 260));
                  }}
                >
                  {ch}
                </button>
              ))}
            </div>
            {vectorsActive && outline && (
              <Flex align="center" gap="3" flexShrink="0" className={styles.vectorLegend}>
                <Text size="1" color="gray">
                  <span className={styles.dotAnchor} aria-hidden="true" /> anchor
                </Text>
                <Text size="1" color="gray">
                  <span className={styles.dotControl} aria-hidden="true" /> control
                </Text>
              </Flex>
            )}
          </Flex>
        )}
      </div>
    </div>
  );
}
