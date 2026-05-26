---
title: "Custom Dictionary — Phase 2.5 Requirements"
type: requirements
status: confirmed
date: 2026-05-26
---

# Custom Dictionary — Phase 2.5 Requirements

## Summary

Personal autocorrect dictionary inside open-wispr that fixes words Whisper consistently mistranscribes. Two complementary mechanisms working together (preventive Whisper prompt biasing + reactive find/replace post-process). Edited via a dedicated GUI window — JSON-only editing explicitly rejected by user. Targets a new `feat/phase-2.5-custom-dictionary` branch ramified from `feat/phase-2-focus-lock-hotkey-ui` (Phase 2 baseline).

---

## Problem Frame

The user dictates daily and certain words come out consistently wrong (e.g., "n8n" transcribes as "enzip", "Evolução Exponencial" as "evolução exponencial"). Today there is no way to teach Whisper or post-correct without manually editing every dictation. The user is non-technical (orchestrator, not programmer) and will grow this dictionary daily — UI ergonomics dominate over implementation simplicity.

---

## Requirements

- R1. Add a personal autocorrect dictionary mechanism with **two reinforcing layers**: preventive (pass dictionary keywords to `whisper-cpp` via `--prompt` so the model biases toward correct words at transcription time) and reactive (post-process Whisper's output with find/replace before pasting).
- R2. Provide a **dedicated GUI editing window** for the dictionary. JSON-only editing is explicitly NOT acceptable. The window must support: add entry, edit cells inline, delete entry, toggle per-entry options (whole-word, case-sensitive).
- R3. Include a **live preview** inside the editing window — test input field + result display, updated in real-time as the user edits entries. Lets the user verify entries before depending on them.
- R4. Add a **global enable/disable toggle** in the menu bar (`Enable Dictionary`, default ON). When disabled, no Whisper prompt is built and no post-process pass runs.
- R5. **Persist the dictionary** across app restarts in the existing `config.json` (same file as Phase 1+2 settings).
- R6. **Empty dictionary is a complete no-op** — no Whisper prompt added, no post-process pass executed, behavior identical to a build without the feature.
- R7. Whisper prompt construction must respect the **~224-token budget** of whisper.cpp. When the dictionary exceeds the budget, truncate entries (insertion-order — first entries win).
- R8. **Unicode normalization** to NFC on entry save AND on match-time, so Portuguese accents work consistently regardless of macOS keyboard input method.
- R9. Match ordering: **longest entries match first** to ensure "evolução exponencial" is matched before just "evolução".
- R10. **Save strategy** in the editing window: debounced 1-second after last keystroke. Avoids hammering disk but stays close to crash-safe.

---

## Scope Boundaries

- The dictionary feature is **post-Whisper** in the pipeline: `Transcriber.transcribe` → `TextPostProcessor.process` (existing) → `DictionaryProcessor.apply` (new) → `inserter.insert`.
- Focus-lock activation (Phase 2) happens AFTER the dictionary processing — paste-target decisions are unchanged.
- The editing window targets the **same activation policy constraints** the `.accessory` app already manages (Phase 2's HotkeyCaptureWindow established the pattern). Window is NSWindow with chrome, not borderless NSPanel.
- The app continues to identify as `com.human37.open-wispr`. Cert (`OpenWispr Local Build`) and TCC grants are unchanged.

### Deferred to Follow-Up Work

- **Search/filter** within the editing window (warranted only when dictionary exceeds ~100 entries).
- **Drag-drop reorder** of entries (ordering is implicit by length anyway).
- **Import/export** (JSON paste, file picker).
- **Per-language dictionaries** (different vocabularies for PT vs EN with auto-switch).
- **Per-app dictionaries** (different vocabularies in Slack vs email).
- **Usage statistics** ("this entry never matched anything" hints).
- **Smart Whisper-prompt truncation strategies** (priority flag, usage frequency, recency-based rotation) — v1 uses insertion-order truncation only.
- **Phonetic / Soundex / Metaphone matching** for "sounds like" variants.
- **Regex pattern support** in the `from` field (advanced users).
- **Multi-profile dictionaries** (work / personal).
- **Cloud sync** of dictionary.
- **Conflict detection** between entries (e.g., shorter prefix of a longer entry).

---

## Key Decisions

- **UI: NSWindow + NSTableView** (standard chrome, draggable, native close behavior). Rationale: codebase is pure AppKit; SwiftUI Table adds inconsistency. NSPanel borderless is fine for one-shot capture (Phase 2's HotkeyCaptureWindow) but not for sustained editing.
- **Activation policy:** app continues `.accessory` always. Window uses `NSApp.activate(ignoringOtherApps:)` before show to receive key events, like `HotkeyCaptureWindow` did. No global toggle to `.regular` while window open (avoids Dock-icon flicker).
- **Persistence inside `config.json`**, not a separate `dictionary.json`. Rationale: consistency with Phase 1+2 pattern, fewer moving parts. Can split later if file grows large.
- **Debounced save (1s after last edit)** in the editing window. Balances crash safety against hammering disk on rapid edits.
- **Live preview is v1, not deferred.** Strong UX win at ~50-100 LOC cost. The user wasn't asked but will benefit.
- **Per-entry toggles: whole-word (default ON) + case-sensitive (default OFF).** Whole-word default prevents accidental "mac" matching inside "macarrão". Case-sensitive opt-in lets users distinguish "TCC" (acronym, preserve case) from "the cat" (no-op normally).
- **Find/replace via `NSRegularExpression`** with `\b` boundaries when whole-word ON. `NSRegularExpression` is Unicode-aware by default — verified mentally; confirm during implementation that `\b` works correctly around accented characters like "evolução".
- **Regex special-char escaping** on the `from` field via `NSRegularExpression.escapedPattern(for:)`. Prevents user input with `.`, `*`, etc. from breaking the matcher.
- **Whisper prompt format:** sentence-style with prefix — `"Common terms: <entry1>, <entry2>, …"` — matches whisper.cpp + OpenAI Whisper documentation guidance. Includes only the `to` values (corrected forms), not the `from` values.
- **Prompt budget guard:** when joined prompt exceeds ~1000 chars (safe margin under 224 tokens), truncate by dropping trailing entries (insertion order). Logging/warning surface deferred to implementation.
- **Menu integration:** single menu item `Edit Dictionary…` + single toggle `Enable Dictionary`. Both at the same level as `Focus Lock` and `Preserve Clipboard` (Phase 2 additions). No new `Dictionary ▶` submenu — overkill for 2 items.
- **Build prompt fresh on every transcription** (vs cached at app start). Cheap operation; avoids staleness when user edits the dictionary mid-session.
- **Branch off `feat/phase-2-focus-lock-hotkey-ui`**, not `main`. Phase 2 hasn't merged upstream yet but is the canonical state of the fork.

---

## Outstanding Questions

(None blocking. Synthesis confirmed by user via "go". Items below are technical questions for the planning phase to resolve.)

- Exact NSWindow size + table column layout (purely cosmetic decision).
- Whether to include a per-window "Test transcription against current dictionary" button as a more direct demo than live preview (defer decision to planning).
- Whether deletions should require confirmation prompt or be instant (latter is more in line with macOS apps; can undo via re-add).
- Hotkey shortcut for opening the window from anywhere (e.g., Cmd+Shift+D)? Out-of-scope unless trivial.

---

## Sources & References

- Phase 2 plan: `docs/plans/2026-04-29-001-feat-phase-2-focus-lock-hotkey-ui-plan.md` — patterns to mirror (HotkeyCaptureWindow, Config additive fields, menu toggle).
- Phase 2 lessons: `[[macOS code signing & TCC]]` in Obsidian — TCC + cert pipeline unchanged for this feature.
- Conversation thread, 2026-05-18 → 2026-05-26 (open-wispr session) — research on Picovoice ecosystem, meeting recorder OSS stack, Whisper prompt biasing capabilities.
- whisper.cpp `--prompt` flag — well-documented in whisper-cpp's README; 224-token budget is the documented limit.
- `NSRegularExpression` Unicode word-boundary behavior — to verify during implementation.

---

## Phase 2.5 Resume Instructions

When the next session opens `/ce-plan` in this repo, it should:

1. Phase 0.2 — auto-discover this document (`docs/brainstorms/2026-05-26-custom-dictionary-requirements.md`)
2. Phase 0.3 — use this as the origin requirements doc, carry forward all R1-R10 + Key Decisions + Scope Boundaries
3. Skip Phase 0.7 solo synthesis (origin doc present)
4. Phase 1 — local research (repo-research-analyst, learnings-researcher). External research probably unnecessary — codebase has all the patterns needed.
5. Phase 1.5 — spec-flow-analyzer for edge cases (Deep depth warrants this).
6. Phase 2-4 — structure + write plan to `docs/plans/2026-05-26-001-feat-custom-dictionary-plan.md` (or whatever sequence number).
7. Phase 5.1.5 brainstorm-sourced synthesis — confirm plan-time decisions before disk write.
8. Phase 5.2 — write plan.
9. Phase 5.3 — confidence check + deepening.
10. Phase 5.3.8 — `ce-doc-review` (mandatory).
11. Phase 5.4 — post-generation menu; expected user choice: `/ce-work` to execute.
