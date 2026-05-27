---
title: "Custom Dictionary — Phase 2.5"
type: feat
status: active
date: 2026-05-26
origin: docs/brainstorms/2026-05-26-custom-dictionary-requirements.md
---

# Custom Dictionary — Phase 2.5

## Summary

Implements personal autocorrect dictionary as six atomic units: Config schema additions with atomic write, pure-function `DictionaryProcessor` (matcher + Whisper prompt builder), `Transcriber --prompt` parameter, `AppDelegate` pipeline wiring across both transcribe call sites with own-app paste-target hardening, status-bar menu integration mirroring Phase 2 toggles, and a new `DictionaryEditorWindow` (NSWindow + NSTableView + live preview + debounced save). All additions are back-compatible: existing `~/.config/open-wispr/config.json` continues to decode without error.

---

## Problem Frame

User dictates daily and certain words come out consistently wrong ("n8n" → "enzip", "Evolução Exponencial" mis-cased). Today there is no way to teach Whisper or post-correct without manually editing every dictation. User is non-technical (orchestrator, not programmer) and will grow this dictionary daily — UI ergonomics dominate over implementation simplicity. See origin doc for full pain narrative.

---

## Requirements

- R1. Two reinforcing layers: preventive (Whisper `--prompt` biasing at transcription time) + reactive (post-process find/replace before paste).
- R2. Dedicated GUI editing window — JSON-only editing is NOT acceptable. Supports add, edit, delete, per-entry toggles (whole-word, case-sensitive).
- R3. Live preview inside editor — test input field + result display, updates in real-time as user edits.
- R4. Global `Enable Dictionary` toggle in menu bar (default ON). When OFF, no prompt is built and no post-process runs.
- R5. Persist dictionary across restarts in existing `config.json`.
- R6. Empty dictionary is complete no-op — no Whisper prompt added, no post-process pass executed.
- R7. Whisper prompt construction respects ~224-token budget. When exceeded, truncate entries (insertion-order — first entries win).
- R8. Unicode normalization to NFC on entry save AND on match-time AND on Whisper output (input-side defence) — Portuguese accents work consistently regardless of macOS keyboard input method.
- R9. Match ordering: longest entries match first (so "evolução exponencial" beats "evolução" alone).
- R10. Debounced save: 1s after last keystroke. Synchronous flush on `windowWillClose` and `applicationWillTerminate`.

---

## Scope Boundaries

- Dictionary is **post-Whisper, pre-focus-lock** in the pipeline: `Transcriber.transcribe` → `TextPostProcessor.process` (existing, conditional on `spokenPunctuation`) → `DictionaryProcessor.apply` (new) → `performFocusLockedPaste` → `TextInserter.insert`.
- Editor window uses NSWindow with standard chrome (not borderless NSPanel — wrong shape for sustained editing).
- App continues to identify as `com.human37.open-wispr`. Cert (`OpenWispr Local Build`) and TCC grants unchanged. No new system-permission surface.
- Branch off `feat/phase-2-focus-lock-hotkey-ui` (Phase 2 baseline), target branch `feat/phase-2.5-custom-dictionary`.

### Deferred to Follow-Up Work

Carried forward from origin doc — explicitly out of scope for v1:

- Search/filter within editor window (warranted only when dictionary exceeds ~100 entries).
- Drag-drop reorder of entries (ordering is implicit by length anyway).
- Import/export (JSON paste, file picker).
- Per-language dictionaries (PT vs EN auto-switch).
- Per-app dictionaries (Slack vs email).
- Usage statistics ("this entry never matched anything" hints).
- Smart Whisper-prompt truncation strategies (priority flag, usage frequency, recency-based rotation) — v1 uses insertion-order truncation only.
- Phonetic / Soundex / Metaphone matching for "sounds like" variants.
- Regex pattern support in `from` field (advanced users).
- Multi-profile dictionaries (work / personal).
- Cloud sync.
- Conflict detection between entries (e.g., shorter prefix of a longer entry).

Plan-local additions (also out of v1 scope):

- Confirmation prompts on row delete (macOS norm = instant, recoverable via re-add).
- Global hotkey to open editor from anywhere (brainstorm marked out-of-scope unless trivial; would require new HotkeyManager registration).
- Per-window "Test transcription against current dictionary" button (live preview already covers).
- XCTest coverage for editor window or pipeline integration (NSWindow lifecycle hard to test cleanly; covered by manual verification checklist instead).
- Upstream PR to `human37/open-wispr` (separate concern; would need scope-trim review).

---

## Context & Research

### Relevant Code and Patterns

- **Pipeline orchestrator:** `Sources/OpenWisprLib/AppDelegate.swift` — `handleRecordingStop:324`, transcribe + post-process call site at `:357-358`, per-recording config snapshot pattern at `:343-346`, `performFocusLockedPaste:403`, reprocess at `:441-442` (second transcribe site).
- **Whisper subprocess:** `Sources/OpenWisprLib/Transcriber.swift:13` — `transcribe(audioURL:)`, argv at `:24-34` is where `--prompt` slots in.
- **NSRegularExpression model:** `Sources/OpenWisprLib/TextPostProcessor.swift:27-40` — existing pattern for `NSRegularExpression(pattern: options: .caseInsensitive)` + `stringByReplacingMatches`. DictionaryProcessor mirrors this shape.
- **Menu wiring:** `Sources/OpenWisprLib/StatusBarController.swift` — `MenuItemTarget:3-7`, Focus Lock toggle `:347-361`, Preserve Clipboard `:363-378` (mirror pattern for `Enable Dictionary`), `Custom…` opener `:316-326` + `:437-448` (mirror pattern for `Edit Dictionary…`), `hotkeyCaptureWindow` ivar `:19` (mirror for `dictionaryEditorWindow`).
- **Window precedent:** `Sources/OpenWisprLib/HotkeyCaptureWindow.swift` — `NSApp.activate(ignoringOtherApps:):112`, dual close+resignKey observers `:124-137`, idempotent cleanup `:311-335`, owner ivar pattern. **Use ownership/cleanup pattern but NOT the NSPanel shape — editor uses chrome'd NSWindow.**
- **Config additive-field convention:** `Sources/OpenWisprLib/Config.swift` — `FlexBool:205-227`, `defaultConfig:151-166`, `load:177-190` (silent fallback to defaults on parse error), `save:196-202` (target for atomic-write change), `effective*` helpers `:138, :146`.
- **Back-compat test convention:** `Tests/OpenWisprTests/ConfigTests.swift:78-89` — `testConfigDecodesWithoutMaxRecordings` is the pattern to mirror for new dictionary fields.
- **Pure-function test convention:** `Tests/OpenWisprTests/TextPostProcessorTests.swift` — structural reference for `DictionaryProcessorTests`.

### Institutional Learnings

- **`.accessory` app windows need `NSApp.activate(ignoringOtherApps:)` before `makeKeyAndOrderFront`** — applies to NSWindow as well as NSPanel. Phase 2 lesson via `HotkeyCaptureWindow.swift:112`. Verify NSTableView cells accept first-responder for inline edit; if not, subclass NSWindow forcing `canBecomeKey`/`canBecomeMain` true (budget ~15 LOC).
- **`Bundle.main.bundleIdentifier == nil`** for SwiftPM executables inside brew `.app` bundles. Phase 2 hit this. Don't introduce; use `ProcessInfo.processInfo.processIdentifier` if any process-identity check is needed (Decision #8 below uses this).
- **`NSRegularExpression`'s `\b` is NOT Unicode-aware** by default — uses ASCII word characters. `\bevolução\b` fails because `ç` is non-word per ASCII `\b`. Must use lookarounds `(?<![\p{L}\p{M}\p{N}_])` + pattern + `(?![\p{L}\p{M}\p{N}_])` when whole-word ON. This is load-bearing for R8+R9 and the only test that genuinely validates the feature's correctness on Portuguese.
- **`Config.save()` is NOT atomic** today — `data.write(to:)` without `[.atomic]`. With debounced saves becoming routine in Phase 2.5, this becomes load-bearing: a crash mid-write can corrupt the entire `config.json` (losing hotkey/language/model too, not just dictionary). Fix in U1.
- **Whisper-cpp 224-token prompt budget** with insertion-order truncation. 1000-char proxy is safe but Portuguese is denser per char than English; if truncation becomes visible, capture whisper-cpp stderr so the signal isn't lost (logging surface deferred to future work).
- **TCC + codesign unchanged** for this feature. No new system-permission surface (no Accessibility / Input Monitoring / Screen Recording / Microphone changes). Ship via `./scripts/ship.sh` per `CLAUDE.md`.

### External References

- whisper.cpp `--prompt` flag — documented in whisper-cpp's README; 224-token budget is the documented limit.
- `NSRegularExpression` ICU semantics — confirmed via Apple's documentation that `\b` requires `.useUnicodeWordBoundaries` or Unicode-property lookarounds for non-ASCII letters.

External research deemed unnecessary per Phase 1.2 decision — codebase has all required patterns (additive Config, NSRegularExpression usage, menu toggle, window lifecycle).

---

## Key Technical Decisions

- **Unicode word boundaries via lookarounds, not `\b`.** Pattern shape when `wholeWord=ON`: `(?<![\p{L}\p{M}\p{N}_])escapedFrom(?![\p{L}\p{M}\p{N}_])`. Rationale: `NSRegularExpression`'s `\b` is ASCII-only by default; `ç`, `ã`, `é` would break matching. Lookarounds are explicit and don't depend on regex option flags. Applies to matcher in DictionaryProcessor; existing `TextPostProcessor.swift:30` is unchanged (latent same bug, but masked by English-only `spokenPunctuation` keywords).
- **`Config.save()` becomes atomic.** Change `data.write(to: configFile)` → `data.write(to: configFile, options: [.atomic])`. Defends against debounced-save crash corruption. Benefits all Config consumers (Phase 1+2 fields also protected). Side effect: brief temp file appearing during writes — invisible to user.
- **Both `escapedPattern(for:)` and `escapedTemplate(for:)` are applied.** `escapedPattern` on the `from` field (prevents regex metachars in user input from breaking the matcher); `escapedTemplate` on the `to` field (prevents `$1`, `$2`, `\\` template metachars from corrupting output).
- **NFC normalization at three points:** entry save (in editor commit handler), entry match-time (inside `apply` for both stored `from` and incoming `text`), and Whisper output (`apply` normalizes input text before matching). Whisper-cpp's UTF-8 output normalization is undefined; NFC at apply-time covers both directions.
- **Editor ↔ global toggle coupling: banner + active preview.** When user toggles `Enable Dictionary` OFF while editor is open, editor shows a banner at the top ("Dictionary is currently disabled in the menu") but preview pane continues to apply entries (preview = "what would happen if enabled"). Best UX: user can validate entries while globally off.
- **Debounce flush triggers: `windowWillClose` + `applicationWillTerminate` only.** No flush on recording start. Accepts ≤1s staleness if user edits and dictates within 1s — extreme edge case in practice (user edits → reads result >1s → dictates). Simpler.
- **Both transcribe call sites apply dictionary.** Live recording (`AppDelegate.swift:357`) and reprocess from "Recent Recordings" submenu (`:441`). Re-transcribing an old recording must honor current dictionary — otherwise surprising.
- **Own-app paste-target filter extended to paste-target time.** Phase 2 filters own-app at snapshot time (recording start). Phase 2.5 extends to paste-target time inside `performFocusLockedPaste`: if frontmost-at-paste is our own app (editor window), log + abort gracefully + restore clipboard. Prevents transcription pasting into the editor's own text fields. Uses `ProcessInfo.processInfo.processIdentifier` (not `Bundle.main.bundleIdentifier`, which is `nil` in SwiftPM brew installs).
- **Editor does NOT call `onConfigChange` after dictionary edits.** Calling it would trigger `AppDelegate.applyConfigChange`, which rebuilds `Transcriber` AND `HotkeyManager` — `HotkeyManager` re-registration during sustained editing would churn Accessibility-tier APIs. Editor only calls `Config.save()`; recording path does fresh `Config.load()` inside `handleRecordingStop` per Phase 2 snapshot pattern. The `Enable Dictionary` *menu toggle* still goes through `onConfigChange` (that's a different code path with a single user click, not continuous edits) so the editor banner updates reactively.
- **Build Whisper prompt fresh on every transcription.** Not cached. Caller passes `prompt` to `transcribe(audioURL:prompt:)` per call. Mid-session edits affect the very next dictation without round-trip overhead.
- **Whisper prompt format:** `"Common terms: " + entries.map(\.to).joined(separator: ", ")` — sentence-style with prefix matches whisper-cpp + OpenAI Whisper documentation. Includes only `to` values (corrected forms), not `from` values.
- **Prompt budget guard:** join → if length > 1000 chars, drop trailing entries (insertion order) until ≤ 1000. Safe margin under documented 224-token limit (Portuguese is denser per char than English; 1000 chars is conservative).
- **Per-entry toggle defaults:** `wholeWord=true` (prevents accidental "mac" matching inside "macarrão"), `caseSensitive=false` (acronyms like "TCC" opt-in).
- **Editor window: NSWindow with `[.titled, .closable, .resizable]`, size 640×480, 4 columns** (From / To / WW / CS). Programmatic NSTableView setup (first table in codebase — no precedent to mirror, follows AppKit standard).
- **Test scope: `DictionaryProcessor` only.** Editor window UI and pipeline integration covered by manual verification checklist (matches Phase 2 posture; NSWindow lifecycle hard to test cleanly in XCTest).

---

## Open Questions

### Resolved During Planning

- **Where does `DictionaryProcessor.apply` slot in?** Between `TextPostProcessor.process` and `performFocusLockedPaste`, unconditionally (gated only by `dictionaryEnabled` flag + non-empty entries — not by `spokenPunctuation`).
- **How does `Transcriber` receive the prompt?** Optional `prompt: String? = nil` parameter on `transcribe(audioURL:prompt:)`. Default `nil` keeps back-compat for tests. Caller builds via `DictionaryProcessor.buildPrompt(from:)`.
- **What is the prompt budget guard's failure mode?** Truncate by insertion order (drop trailing entries until ≤ 1000 chars). Truncation is silent in v1; logging/UI surface deferred.
- **Per-entry toggle persistence shape:** `wholeWord: FlexBool?` + `caseSensitive: FlexBool?` on `DictionaryEntry`. Defaults via `?.value ?? true/false` at consumer sites (mirror Phase 2's `?.value ?? default` pattern).
- **NSWindow dimensions:** 640×480, 4 columns (From, To, WW, CS). Cosmetic — adjust during implementation if cramped.
- **Delete confirmation:** none. Instant delete on row remove + delete-button click (macOS norm; recoverable via re-add).

### Deferred to Implementation

- **NSWindow first-responder behavior in `.accessory` app for inline-edit NSTableView cells.** Verify cells accept editing on Tab/Click; if not, subclass NSWindow forcing `canBecomeKey`/`canBecomeMain` true (~15 LOC budget). If the subclass fallback also fails to make cells editable: stop, escalate, and consider a sheet-based add/edit/delete fallback (NSAlert with text fields) rather than expanding scope unboundedly.
- **Exact NSTableView cell view shape** (view-based with NSTextField for from/to, NSButton checkbox for toggles). AppKit standard; implementer chooses concrete cell-view setup.
- **Live preview field type** (NSTextField single-line for v1; could become NSTextView if user pastes multi-line).
- **Add-row/delete-row button placement** (likely bottom-left under table, AppKit standard).
- **Whether whisper-cpp stderr is captured anywhere greppable today** (if not, leave as-is; logging is deferred work).
- **Editor empty-state affordance.** First-launch shows an empty NSTableView (zero entries). A centered secondary-color label like "No entries yet. Click Add Entry to get started." over the scroll view removes the only moment where a non-technical user has to guess what to do. ~3 LOC; implementer's call.
- **Editor cell-commit triggers.** Must commit on Return AND on focus-loss (Tab to next field, click outside). Wire via NSTextField target/action (Return) + `controlTextDidEndEditing` delegate (focus-out). Without focus-out commit, text typed before clicking Add Entry or another row is silently discarded.
- **Editor delete/add row interaction details.** Delete button enabled only when a row is selected; deletes selected row; selection moves to same index after. Add button appends new entry with defaults (wholeWord=true, caseSensitive=false), selects it, enters edit mode on `From` cell.
- **Chained-replacement policy.** Sequential per-entry over running text means entry B can match entry A's output (e.g., A `{enzip→n8n}` followed by B `{n8n→N8N}` produces N8N). Accept as a feature (composition) and add 1 test case to U2's scenarios. Self-referential cycles are impossible because each pass runs to completion before the next entry; `escapedPattern` matches literal `from` only.
- **Snapshot timing for dictionary state.** Currently snapshotted at recording-STOP (matches Phase 2 pattern). Toggling `Enable Dictionary` between recording-start and stop affects the in-flight recording. Accept as documented behavior (the toggle requires a deliberate menu click); if user surprise reports surface, consider moving the dictionary snapshot to `handleRecordingStart`.
- **VoiceOver / keyboard navigation.** Set `accessibilityLabel` on each checkbox cell button (column + row index), on `previewInput` ("Test phrase input"), on `previewOutput` ("Preview result, read-only"). Tab order: From → To → WW → CS → next row's From → Add → Delete → preview input. AppKit defaults are reasonable but not sufficient for non-technical-user UX targets.

---

## High-Level Technical Design

> *This illustrates the intended approach and is directional guidance for review, not implementation specification. The implementing agent should treat it as context, not code to reproduce.*

### Pipeline data flow

```
Hotkey press
  ↓
AudioRecorder.startRecording
  ↓ (user releases hotkey)
[SNAPSHOT in handleRecordingStop, on main:
   target, focusLock, preserve, pasteDelay        (Phase 2)
   dictEnabled, dictEntries, dictPrompt           (NEW — Phase 2.5)
]
  ↓
DispatchQueue.global(qos: .userInitiated):
  ↓
  raw = transcriber.transcribe(audioURL, prompt: dictPrompt)   ← --prompt biases Whisper toward `to` values
  ↓
  text = (spokenPunctuation) ? TextPostProcessor.process(raw) : raw
  ↓
  text = (dictEnabled && !dictEntries.isEmpty)
           ? DictionaryProcessor.apply(text, entries: dictEntries)    ← post-process find/replace
           : text
  ↓
DispatchQueue.main.async:
  ↓
  performFocusLockedPaste(text, target: ...)
    ├── if target alive + activates correctly → paste there
    ├── if target nil/dead → check frontmost
    │     ├── if frontmost is our own app (editor) → log + abort + restore clipboard   ← NEW (per "Own-app paste-target filter" decision below)
    │     └── else → paste into frontmost
    └── (clipboard restoration per `preserveClipboard`)
```

### Matcher behavior matrix

Per-entry toggles drive pattern construction. Matcher runs entries in **descending length of `from` order** (R9 — longest match first).

| `wholeWord` | `caseSensitive` | Pattern wrapper                                            | Regex options          |
|-------------|-----------------|------------------------------------------------------------|------------------------|
| ON          | ON              | `(?<![\p{L}\p{M}\p{N}_])escapedFrom(?![\p{L}\p{M}\p{N}_])` | `[]`                   |
| ON          | OFF             | `(?<![\p{L}\p{M}\p{N}_])escapedFrom(?![\p{L}\p{M}\p{N}_])` | `[.caseInsensitive]`   |
| OFF         | ON              | `escapedFrom`                                              | `[]`                   |
| OFF         | OFF             | `escapedFrom`                                              | `[.caseInsensitive]`   |

`escapedFrom = NSRegularExpression.escapedPattern(for: entry.from.precomposedStringWithCanonicalMapping)`. Template uses `NSRegularExpression.escapedTemplate(for: entry.to.precomposedStringWithCanonicalMapping)`.

### Whisper prompt construction

```
Input:  entries (insertion-ordered, with toggles)
Output: String? (nil if no usable entries)

1. Filter: drop entries with empty/whitespace `to`
2. NFC-normalize each `to` value
3. Dedupe (preserve first occurrence's position)
4. If list empty → return nil
5. Build: "Common terms: " + tos.joined(", ")
6. If result.count > 1000 → drop trailing tos one-by-one until count ≤ 1000
7. Return result
```

### Editor window enabled/disabled feature matrix

| `dictionaryEnabled` | dictionary entries | Whisper `--prompt` arg passed? | `DictionaryProcessor.apply` runs? | Editor banner state          |
|---------------------|--------------------|--------------------------------|-----------------------------------|------------------------------|
| OFF                 | any                | NO                             | NO                                | "Dictionary is disabled"     |
| ON                  | empty              | NO (builder returns nil)       | NO (early-return)                 | hidden                       |
| ON                  | non-empty          | YES                            | YES                               | hidden                       |

Live preview pane always runs `apply` against in-memory entries, regardless of global toggle (preview = "what would happen if enabled").

---

## Implementation Units

- U1. **Config schema additions + atomic write**

**Goal:** Add `DictionaryEntry` type and dictionary fields to Config; make `Config.save()` atomic so debounced saves can't corrupt config.json on crash.

**Requirements:** R5, R6 (groundwork), R8 (NFC storage entry point), R10 (atomic-write enabler).

**Dependencies:** None.

**Files:**
- Modify: `Sources/OpenWisprLib/Config.swift`
- Modify: `Tests/OpenWisprTests/ConfigTests.swift`

**Approach:**
- Add `public struct DictionaryEntry: Codable, Equatable` with fields `from: String`, `to: String`, `wholeWord: FlexBool?`, `caseSensitive: FlexBool?`. Default consumer access via `?.value ?? true` for wholeWord, `?.value ?? false` for caseSensitive.
- Add to `Config`: `public var dictionary: [DictionaryEntry]?`, `public var dictionaryEnabled: FlexBool?`.
- Update `defaultConfig` literal with `dictionary: nil`, `dictionaryEnabled: FlexBool(true)`.
- Change `Config.save()`'s `data.write(to: configFile)` → `data.write(to: configFile, options: [.atomic])`. Single-line change; mirrors Phase 1+2 file shape otherwise.
- Optional: nested vs sibling type — keep `DictionaryEntry` in `Config.swift` to keep all persistence types co-located. Promote to own file only if file grows past ~300 lines.

**Patterns to follow:**
- `Sources/OpenWisprLib/Config.swift:138, :146` — `effective*` helper convention (apply to per-entry toggle defaults via local accessor or inline `?? default`).
- Phase 2 additive-field convention from `docs/plans/2026-04-29-001-feat-phase-2-focus-lock-hotkey-ui-plan.md` U1.

**Test scenarios:**
- Happy path: round-trip Config with 2-entry dictionary → encode JSON → decode → equals original (including per-entry toggles).
- Edge case: decode JSON missing `dictionary` and `dictionaryEnabled` keys → both nil → consumers see defaults (mirror `testConfigDecodesWithoutMaxRecordings` at `ConfigTests.swift:78-89`).
- Edge case: decode `DictionaryEntry` JSON missing `wholeWord` / `caseSensitive` → both nil → defaults apply at consumer.
- Edge case: empty dictionary array `[]` round-trips as `[]`.
- Edge case: dictionary with one entry whose `from` contains accented chars round-trips byte-equal.
- Integration (manual): two saves issued back-to-back don't produce malformed JSON when read by next `Config.load()`. Atomic-write smoke test only — full crash-mid-write test is impractical in XCTest.

**Verification:**
- `swift test` passes all ConfigTests including back-compat decode.
- Manually decode user's actual current `~/.config/open-wispr/config.json` after applying this change — must succeed without warnings on stderr.
- Manual: rapidly toggle `Focus Lock` and `Preserve Clipboard` ON/OFF (3-4 cycles each) post-change, then check `config.json` is well-formed JSON and all Phase 1+2 fields persist correctly. The `[.atomic]` flag affects **every** `Config.save` caller (not just the editor's debounced save), so existing menu-toggle behavior must remain visible-equivalent.

---

- U2. **DictionaryProcessor pure function (matcher + prompt builder)**

**Goal:** Implement the matcher and the Whisper prompt builder as side-effect-free static functions.

**Requirements:** R1 (both layers), R6 (empty no-op), R7 (budget truncation), R8 (NFC), R9 (longest-match-first).

**Dependencies:** U1 (DictionaryEntry type).

**Files:**
- Create: `Sources/OpenWisprLib/DictionaryProcessor.swift`
- Create: `Tests/OpenWisprTests/DictionaryProcessorTests.swift`

**Approach:**
- `public struct DictionaryProcessor` with two static functions, mirroring `TextPostProcessor.swift` structural shape.
- `apply(_ text: String, entries: [DictionaryEntry]) -> String`:
  - Early-return `text` unchanged if `entries.isEmpty`.
  - NFC-normalize input text once at top.
  - Sort entries by `from.count` descending — longest first (R9).
  - For each entry: NFC-normalize `from` and `to`; skip if `from` is empty or whitespace-only (defensive); build pattern via `NSRegularExpression.escapedPattern(for:)`; wrap with Unicode lookarounds when `wholeWord=true`; build template via `NSRegularExpression.escapedTemplate(for:)`; compile with `.caseInsensitive` when `caseSensitive=false`; apply `stringByReplacingMatches`.
  - If any entry's pattern fails to compile (defensive — theoretically impossible after escaping), skip that entry, do not abort the whole apply.
  - Return final text.
- `buildPrompt(from entries: [DictionaryEntry], budget: Int = 1000) -> String?`:
  - Filter empty/whitespace `to` values; NFC-normalize each remaining `to`; dedupe preserving first occurrence.
  - If empty after filter → return nil.
  - Build `"Common terms: " + tos.joined(separator: ", ")`.
  - If `result.count > budget`, drop trailing entries one at a time, rebuilding the sentence each time, until `result.count ≤ budget`.
  - Return result.

**Patterns to follow:**
- `Sources/OpenWisprLib/TextPostProcessor.swift:27-40` — NSRegularExpression compile + replace flow, NFC and `try?` defensive shape.

**Test scenarios:**
- Happy path: `apply("I use enzip", [enzip→n8n, wholeWord=true])` → `"I use n8n"`.
- Happy path: multi-word `apply("essa evolução exponencial é boa", [evolução exponencial→Evolução Exponencial])` → `"essa Evolução Exponencial é boa"`.
- Edge case: empty dictionary `apply("foo", [])` → `"foo"` unchanged.
- Edge case: empty input `apply("", [enzip→n8n])` → `""`.
- Edge case: entry with `from=""` is silently skipped (no replacement attempted).
- Unicode boundary ON: `apply("a evolução exponencial", [evolução→X, wholeWord=true])` → `"a X exponencial"`.
- Unicode boundary ON: `apply("subevolução", [evolução→X, wholeWord=true])` → `"subevolução"` (no match — bound check works around `ç`).
- Unicode boundary OFF: `apply("subevolução", [evolução→X, wholeWord=false])` → `"subX"`.
- Case-sensitive ON: `apply("tcc paper", [TCC→TCC, caseSensitive=true])` → `"tcc paper"` unchanged.
- Case-insensitive default: `apply("HELLO world", [hello→Olá, caseSensitive=false])` → `"Olá world"`.
- Longest-match-first: `apply("essa evolução exponencial", [evolução exponencial→A, evolução→B])` → `"essa A"` (not `"essa B exponencial"`).
- NFC normalization: input as NFD-decomposed `é` (e + combining acute) matches entry stored as NFC `é`.
- Regex safety in `from`: `apply("100 apples", [1.0→VERSION, wholeWord=false])` → `"100 apples"` (no match — `.` is escaped, not "any char").
- Template safety in `to`: `apply("placeholder", [placeholder→$1])` → `"$1"` literal, not capture group.
- Template safety: `apply("foo", [foo→a\\b])` outputs literal `a\b`.
- buildPrompt happy: `buildPrompt([e1, e2, e3])` → `"Common terms: e1.to, e2.to, e3.to"`.
- buildPrompt empty: `buildPrompt([])` → `nil`.
- buildPrompt budget: 100 entries with long `to` values exceeding 1000 chars → result `.count ≤ 1000`, trailing entries dropped, leading entries preserved in order.
- buildPrompt edge: entries with empty `to` filtered before sentence build.
- buildPrompt NFC: entry `to` stored as NFD is NFC in the output sentence.

**Verification:**
- `swift test` passes all DictionaryProcessorTests including all Unicode-boundary cases (this is the test that validates R8+R9 correctness on Portuguese — load-bearing).

---

- U3. **Transcriber `--prompt` parameter**

**Goal:** Allow Transcriber to pass `--prompt <string>` to whisper-cpp at transcription time.

**Requirements:** R1 (preventive layer).

**Dependencies:** None (independent of U1/U2 at signature level; AppDelegate in U4 ties them).

**Files:**
- Modify: `Sources/OpenWisprLib/Transcriber.swift`

**Approach:**
- Change signature: `public func transcribe(audioURL: URL, prompt: String? = nil) throws -> String`.
- In the argv build (`Transcriber.swift:24-34`), after existing args, append `["--prompt", prompt]` only when `prompt != nil && !prompt.isEmpty`.
- Default `nil` keeps existing tests and callers source-compatible.

**Patterns to follow:**
- Existing argv construction at `Sources/OpenWisprLib/Transcriber.swift:24-34`.

**Test scenarios:**
- Test expectation: none in unit tests — subprocess argv is not introspectable without restructuring; existing `TranscriberTests` for `stripWhisperMarkers` continue to pass. Verified via integration in U4 + manual verification checklist (record with non-empty dictionary, confirm whisper-cpp received `--prompt` via stderr/log inspection).

**Verification:**
- `swift build` succeeds; existing TranscriberTests still pass; default-argument call site doesn't break.

---

- U4. **AppDelegate pipeline wiring + own-app paste filter**

**Goal:** Wire `DictionaryProcessor` into both transcribe call sites; extend own-app filter from snapshot-time to paste-target time.

**Requirements:** R1 (both layers), R6 (gated execution).

**Dependencies:** U1 (Config), U2 (DictionaryProcessor), U3 (Transcriber signature).

**Files:**
- Modify: `Sources/OpenWisprLib/AppDelegate.swift`

**Approach:**
- In `handleRecordingStop` (snapshot block around `:343-346`), add a **fresh disk read** for dictionary fields — `self.config` would not reflect editor saves because the editor intentionally does NOT call `onConfigChange` (see "Editor does NOT call `onConfigChange`" decision above). Without this fresh load, edits made in the editor would not propagate to the next recording until app restart.
  - `let freshCfg = Config.load()` (fresh disk read for dictionary-only — Phase 1+2 fields continue to read from `self.config` since they propagate through `applyConfigChange`)
  - `let dictEnabled = freshCfg.dictionaryEnabled?.value ?? true`
  - `let dictEntries = freshCfg.dictionary ?? []`
  - `let dictPrompt = (dictEnabled && !dictEntries.isEmpty) ? DictionaryProcessor.buildPrompt(from: dictEntries) : nil`
- In the off-main `DispatchQueue.global` closure:
  - Update transcribe call: pass `prompt: dictPrompt`.
  - After the existing `TextPostProcessor.process` line (`:358`), apply: `text = (dictEnabled && !dictEntries.isEmpty) ? DictionaryProcessor.apply(text, entries: dictEntries) : text`.
- In `reprocess(audioURL:)` (around `:441-442`), **introduce** the same fresh-Config-load + snapshot + prompt + apply pattern. Reprocess has no existing snapshot block today (it reads `self.config.spokenPunctuation` directly inside its async closure), so this is greenfield wiring with the same shape as `handleRecordingStop` — not a copy of an existing pattern.
- Own-app paste filter in `performFocusLockedPaste`:
  - Before the fallback paste-into-frontmost path, check `NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier`.
  - If true: log `"focus-lock: paste-target is our own app, aborting"`, restore clipboard per `preserveClipboard` setting if it was overwritten, do not paste.
  - Otherwise: existing fallback path (paste into frontmost).
  - **Note:** this filter applies **only** to `handleRecordingStop`'s pipeline — `reprocess` writes the transcript directly to the pasteboard (`AppDelegate.swift:433-465` does not go through `performFocusLockedPaste`), so reprocess never targets an app for paste and the filter is a no-op there.
- **Concurrency note:** All Config saves (menu toggles, editor flushSave) run on the main thread. Swift's main run-loop serializes closures atomically, so load-modify-save sequences are race-free **as long as no future change introduces off-main Config writes**. If that invariant is ever broken, this section must be revisited.

**Patterns to follow:**
- Per-recording snapshot at `Sources/OpenWisprLib/AppDelegate.swift:343-346` (Phase 2 pattern — capture by value before dispatch). Dictionary fields use a fresh `Config.load()` instead of `self.config` for the reason stated above.
- Own-app filter at snapshot time at `:296-302` (existing Phase 2 pattern — extend to paste-target time).

**Test scenarios:**
- Test expectation: none in unit tests — full pipeline integration; covered by manual verification checklist.

**Verification:**
- `swift build` succeeds.
- Manual: dictate with dictionary entries — output reflects find/replace (R1 reactive layer).
- Manual: reprocess an old recording from "Recent Recordings" submenu — dictionary applies same as live (Decision: both call sites).
- Manual: open editor window, bring it to front, hold recording hotkey, release — transcribed text does NOT appear in editor's text fields; log shows "paste-target is our own app" line.

---

- U5. **DictionaryEditorWindow (NSWindow + NSTableView + live preview + debounced save)**

**Goal:** Implement the editor UI window with inline-edit table, live preview pane, debounced save, and banner reactive to global toggle.

**Requirements:** R2 (GUI editing), R3 (live preview), R8 (NFC at save), R10 (debounced save, flush on close).

**Dependencies:** U1 (Config + DictionaryEntry), U2 (DictionaryProcessor for live preview).

**Files:**
- Create: `Sources/OpenWisprLib/DictionaryEditorWindow.swift`

**Approach:**
- `public class DictionaryEditorWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate`
- Owns: `window: NSWindow`, `tableView: NSTableView`, `previewInput: NSTextField`, `previewOutput: NSTextField`, `bannerLabel: NSTextField` (visible when `dictionaryEnabled = false`), add/delete row buttons.
- In-memory state: `entries: [DictionaryEntry]` (working copy, NFC-normalized on commit), `saveDebounceTimer: Timer?`, `didCleanup: Bool = false`.
- `init(onDictionaryEnabledChanged:)` — load initial entries from `Config.load()`; closure lets parent forward menu-toggle changes for banner updates.
- `public func show()`:
  - Create NSWindow with `[.titled, .closable, .resizable]`, size 640×480, centered on `NSScreen.main.visibleFrame`.
  - Build content view programmatically: banner label at top (hidden initially); NSTableView inside NSScrollView with 4 columns (From, To, WW, CS); add/delete row buttons under table; preview input field + output label at bottom.
  - Set `window.delegate = self`.
  - `NSApp.activate(ignoringOtherApps: true)` then `window.makeKeyAndOrderFront(nil)`.
  - Initial banner state from current `Config.load().dictionaryEnabled`.
- NSTableView delegate methods: `numberOfRows`, `viewFor` (NSTextField cells for From/To with `target/action` wired to commit handler; NSButton checkbox cells for WW/CS).
- On any cell commit or toggle change: NFC-normalize the value, update in-memory `entries`, call `recomputePreview()`, call `scheduleSave()`.
- `recomputePreview()`: read `previewInput.stringValue`, run `DictionaryProcessor.apply(input, entries: entries)`, set `previewOutput.stringValue`. Always runs regardless of `dictionaryEnabled` state (preview = "what would happen if enabled").
- `scheduleSave()`: invalidate existing `saveDebounceTimer`; schedule new 1.0s `Timer.scheduledTimer` → `flushSave()`.
- `flushSave()`: `var cfg = Config.load(); cfg.dictionary = entries; try? cfg.save()`. Does NOT call any `onConfigChange` upward — avoids triggering `applyConfigChange` and HotkeyManager re-registration (Decision: editor doesn't fire onConfigChange).
- `windowWillClose`: synchronously call `flushSave()` if timer pending, invalidate timer, set `didCleanup = true`. Mirror idempotency from `HotkeyCaptureWindow.swift:311-335`.
- Also register `applicationWillTerminate` observer that calls `flushSave()`.
- Public method `setDictionaryEnabled(_ enabled: Bool)` — called from parent (StatusBarController) when menu toggle changes; updates banner visibility, re-runs `recomputePreview()`.

**Patterns to follow:**
- `Sources/OpenWisprLib/HotkeyCaptureWindow.swift` — ownership, observer registration, `didCleanup` idempotency, `NSApp.activate` requirement for `.accessory` apps. **Reuse ownership/cleanup patterns; do NOT reuse NSPanel/borderless shape.**
- `Sources/OpenWisprLib/StatusBarController.swift:19, :446` — single-instance window ivar pattern (StatusBarController in U6 holds the editor window).

**Execution note:** Verify NSTableView cells accept first-responder for inline edit in `.accessory` app. If editing fails to commit on Tab/Click, subclass `NSWindow` overriding `canBecomeKey`/`canBecomeMain` to always return `true` (~15 LOC). This is the highest-probability failure mode for the unit.

**Test scenarios:**
- Test expectation: none in XCTest — NSWindow lifecycle, Timer-based debounce, and cell-edit handlers are awkward to test cleanly. Covered by manual verification checklist:
  - Open editor via menu → add entry "enzip → n8n" → wait 1s → verify `~/.config/open-wispr/config.json` contains entry.
  - Edit existing entry's `to` field → wait 1s → verify config.json updated.
  - Toggle WW/CS on a row → wait 1s → verify config.json reflects.
  - Type in preview input → output label updates immediately (synchronous, no debounce).
  - Toggle `Enable Dictionary` OFF in menu while editor open → banner appears → preview still applies entries.
  - Close window with edit pending (<1s since last keystroke) → reopen → edit IS present (flush-on-close worked).
  - Cmd+Q with edit pending → reopen app → edit IS present (`applicationWillTerminate` flush worked).
  - Click `Edit Dictionary…` menu item with window already open → no second window appears, existing window comes to front.

**Verification:**
- `swift build` succeeds; window opens; entries persist; debounce visibly waits ~1s; banner toggles on/off; manual checklist passes.

---

- U6. **StatusBarController menu integration**

**Goal:** Add `Enable Dictionary` toggle and `Edit Dictionary…` menu item; wire window opener with single-instance semantics.

**Requirements:** R4 (menu toggle).

**Dependencies:** U1 (Config field), U5 (editor window class).

**Files:**
- Modify: `Sources/OpenWisprLib/StatusBarController.swift`

**Approach:**
- Add ivar `private var dictionaryEditorWindow: DictionaryEditorWindow?` near `:19` (mirror `hotkeyCaptureWindow` ivar).
- In `buildMenu()` around `:378-380` (after Preserve Clipboard, before Copy Last Dictation separator):
  - Add `Enable Dictionary` toggle mirroring Focus Lock at `:347-361`:
    - `MenuItemTarget` closure: load Config, flip `dictionaryEnabled` value, save, call `onConfigChange?(cfg)` so AppDelegate picks up + forward `setDictionaryEnabled` to `dictionaryEditorWindow` (if open) so banner updates.
    - State: `(config.dictionaryEnabled?.value ?? true) ? .on : .off`.
  - Add `Edit Dictionary…` opener mirroring `Custom…` pattern at `:316-326 + :437-448`:
    - Closure calls `openDictionaryEditor()`.
    - `openDictionaryEditor()`: if `dictionaryEditorWindow != nil` and its window is visible → `makeKeyAndOrderFront`; else instantiate new `DictionaryEditorWindow(onDictionaryEnabledChanged:)`, retain, call `show()`. On `windowWillClose`, set ivar to nil (idempotent — could be a closure passed into editor's init, or via NSWindow notification).

**Patterns to follow:**
- `Sources/OpenWisprLib/StatusBarController.swift:347-361` (Focus Lock toggle — exact template for `Enable Dictionary`).
- `Sources/OpenWisprLib/StatusBarController.swift:316-326, :437-448` (Custom… opener — template for `Edit Dictionary…`).
- `Sources/OpenWisprLib/StatusBarController.swift:19, :446` (window ivar for single-instance semantics).

**Test scenarios:**
- Test expectation: none — menu wiring; behavior validated through ConfigTests (U1) for the toggle's persistence and through manual verification (U5) for the window opener.

**Verification:**
- Menu shows `Enable Dictionary` (checkmark reflects state) and `Edit Dictionary…` in correct order.
- Toggle persists across restart.
- `Edit Dictionary…` opens window; clicking again with window open brings existing window to front (no duplicate).
- Toggling `Enable Dictionary` OFF while editor open → editor banner appears.

---

## System-Wide Impact

- **Interaction graph:** `AppDelegate.handleRecordingStop` and `AppDelegate.reprocess` both gain a `DictionaryProcessor.apply` call site and pass `prompt:` to `Transcriber.transcribe`. `StatusBarController` gains a second window-owner ivar. No new observers or notification subscriptions outside the editor's `applicationWillTerminate` hook.
- **Error propagation:** `DictionaryProcessor.apply` is total (no `throws`); per-entry regex compile errors are caught and skipped silently per Key Decision. `Config.save()` errors propagate as before (no behavior change — just adds `.atomic` flag). `Transcriber.transcribe` continues to throw its existing `TranscriberError` cases unchanged.
- **State lifecycle risks:** Debounced save during sustained editing → flush hooks on window close + app terminate prevent loss. Atomic write prevents partial-file corruption. Per-recording config snapshot (Phase 2 pattern, extended in U4) prevents mid-Whisper data race on dictionary state.
- **API surface parity:** `Transcriber.transcribe(audioURL:)` callers using default `prompt: nil` are source-compatible. No other public API changes.
- **Integration coverage:** Cross-layer scenarios (editor save → next recording sees updated entries → DictionaryProcessor applies them → paste into target app) are not unit-testable; covered by manual verification checklist per Phase 2 posture.
- **Unchanged invariants:** Cert/TCC posture unchanged; `com.human37.open-wispr` bundle ID unchanged; no new system-permission surface; `HotkeyManager` registration cadence unchanged (editor doesn't trigger `applyConfigChange`); Phase 1 audio feedback and Phase 2 focus-lock continue to operate identically.

---

## Risks & Dependencies

| Risk | Mitigation |
|------|------------|
| `NSRegularExpression`'s `\b` is ASCII-only and would break Portuguese matching | Use `(?<![\p{L}\p{M}\p{N}_])` lookarounds; XCTest validates accented inputs (`evolução`) as part of U2 — load-bearing test |
| `Config.save()` non-atomic + new debounced saves → crash mid-write corrupts entire config.json | `[.atomic]` flag in U1; benefits all Config fields, not just dictionary |
| NSTableView cells refuse first-responder in `.accessory` app | Verified during U5 implementation; fallback is NSWindow subclass forcing `canBecomeKey`/`canBecomeMain` true (~15 LOC) |
| Editor save triggers `applyConfigChange` → HotkeyManager churn every 1s during editing | Editor calls `Config.save()` only, not `onConfigChange`; recording path does fresh `Config.load()` (per Phase 2 pattern) |
| Transcription pastes into editor window itself | Own-app filter extended from snapshot-time to paste-target time in U4 using `ProcessInfo.processInfo.processIdentifier` |
| Prompt budget guard truncates silently | Accepted for v1 per brainstorm; future work captures whisper-cpp stderr for visibility |
| Whisper output not NFC-normalized → entry storage NFC mismatch | NFC normalize input text inside `DictionaryProcessor.apply` (input-side defence beyond brainstorm's R8) |
| Reprocess from "Recent Recordings" submenu would skip dictionary if only `handleRecordingStop` is wired | U4 mirrors the wiring to `reprocess(audioURL:)` |
| User has 100+ entries with long values → prompt exceeds 1000 chars and gets truncated invisibly | Insertion-order truncation per R7; user-visible signal deferred to follow-up work |
| Template metachars in `to` (e.g., `$1`) corrupt output | `escapedTemplate(for:)` in U2 |
| App identifies as `com.human37.open-wispr` BUT `Bundle.main.bundleIdentifier == nil` in SwiftPM brew install | Use `ProcessInfo.processInfo.processIdentifier` for own-app checks (per Phase 2 learning) |

---

## Documentation / Operational Notes

- **Build & ship:** `./scripts/ship.sh` (canonical pipeline). Cert `OpenWispr Local Build` unchanged. TCC grant survives. No re-grant required by user.
- **Branch:** `feat/phase-2.5-custom-dictionary` off `feat/phase-2-focus-lock-hotkey-ui`.
- **CHANGELOG.md entry** at completion summarizing units shipped, behavior changes, file paths touched, and the atomic-write Config improvement (benefits future phases too).
- **No new docs/solutions/ entries** in scope; codebase still uses CHANGELOG + plan files for institutional knowledge per current convention.

---

## Sources & References

- **Origin document:** [docs/brainstorms/2026-05-26-custom-dictionary-requirements.md](../brainstorms/2026-05-26-custom-dictionary-requirements.md)
- **Phase 2 plan (patterns to mirror):** [docs/plans/2026-04-29-001-feat-phase-2-focus-lock-hotkey-ui-plan.md](2026-04-29-001-feat-phase-2-focus-lock-hotkey-ui-plan.md)
- **Pipeline orchestrator:** `Sources/OpenWisprLib/AppDelegate.swift`
- **Existing matcher model:** `Sources/OpenWisprLib/TextPostProcessor.swift`
- **Whisper subprocess invocation:** `Sources/OpenWisprLib/Transcriber.swift`
- **Menu wiring + window ownership precedent:** `Sources/OpenWisprLib/StatusBarController.swift`
- **NSWindow activation pattern reference (NOT shape reference):** `Sources/OpenWisprLib/HotkeyCaptureWindow.swift`
- **Config persistence:** `Sources/OpenWisprLib/Config.swift`
- **Back-compat test pattern:** `Tests/OpenWisprTests/ConfigTests.swift:78-89`
- **Pure-function test pattern:** `Tests/OpenWisprTests/TextPostProcessorTests.swift`
- **whisper.cpp `--prompt` documentation:** https://github.com/ggerganov/whisper.cpp (README; 224-token budget)
- **`NSRegularExpression` Unicode word-boundary behavior:** Apple AppKit documentation; `\b` is ASCII-only by default
- **Brainstorm supersession note:** The origin brainstorm's Key Decisions bullet 7 states "`NSRegularExpression` is Unicode-aware by default — verified mentally; confirm during implementation that `\b` works correctly around accented characters like `evolução`." This is **factually incorrect** — `\b` in NSRegularExpression uses ASCII word characters and would silently break Portuguese matching. This plan supersedes that claim with the first Key Technical Decision (Unicode-property lookarounds). An implementer cross-referencing the brainstorm should follow the plan's lookaround pattern, not the brainstorm's `\b` recommendation.
