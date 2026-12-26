// The open document, and what the page shows around pdf.js's viewer.

import { computed, effect, signal } from "@aerogel/ui/signals";
import type { LaunchFile } from "../../md-shared/ui/files";

export const name = signal("");
export const dirty = signal(false);
/** `baseline` is the file as it was opened or last saved. `handle` is null if it can't be saved in place. */
export const doc = {
  handle: null as FileSystemFileHandle | null,
  grant: null as LaunchFile | null,
  baseline: null as File | null,
  saving: false,
};

export const title = computed(() => (name.value ? `${dirty.value ? "• " : ""}${name.value}` : "md-pdf"));
effect(() => {
  document.title = title.value;
});

export interface ListedFile {
  name: string;
  open: () => void;
}
/** The start screen, shown when this isn't null. */
export const start = signal<{
  error: string;
  recent: ListedFile[];
  folder: { name: string; files: ListedFile[] } | null;
} | null>(null);

export const toast = signal<{ message: string; isError: boolean } | null>(null);
let toastTimer = 0;
export function showToast(message: string, isError = false) {
  toast.value = { message, isError };
  clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => (toast.value = null), isError ? 4500 : 2000);
}

export interface Question {
  title: string;
  message: string;
  /** Besides Cancel. The last one is the main answer. */
  answers: string[];
}
export const question = signal<(Question & { answer: (label: string) => void }) | null>(null);

/** Resolves with the label of the chosen answer, or "" for Cancel. */
export function ask(asked: Question): Promise<string> {
  return new Promise((resolve) => {
    question.value = {
      ...asked,
      answer(label) {
        question.value = null;
        resolve(label);
      },
    };
  });
}

export const errorText = (err: any) => err?.message || String(err);
