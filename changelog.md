# Changelog

Notable VoiceType changes, newest first. Earlier history is summarized from the git log.

## 2026-12-30 — Speech model switched to Parakeet Ultra
- Changed: speech recognition uses Parakeet Ultra instead of Parakeet v3, for fewer misheard words at the same speed. This needed FluidAudio 0.15.7 → 0.18.8. Its newer number writer also stops Regular mode dropping small words ("1 proton 1 electron" is now "1 proton and 1 electron").
- Verified on this Mac (M5) with 774 public recordings: word errors English 5.81% → 5.33% short and 7.94% → 6.48% long; Russian 5.72% → 4.87% short and 6.01% → 4.93% long. Lost phrases fell from 9 to 4. Details in `docs/DICTATION_QUALITY.md`. Regular tests, packaging test, real-model speech replays and the smoke test pass. The polishing comparison and memory test were not re-run, because the polish model and its library did not change.
- Remaining: not yet tried with the user's own microphone. One recording that switches between English and Russian sentences still often loses one language, as before. The v3 model (1 GB) stays in `~/Library/Application Support/FluidAudio/Models` for rollback.
- Build note: after a FluidAudio update, a build error about `nemo_normalize_sentence_lang_with_options` means an old generated header is left in `.build/out/Products/*/include`; move `nemo_text_processing.h` and `module.modulemap` out of that folder.

## 2026-12-01 (later) — Smarter lookahead guessing; live draft tried and dropped
- Changed: guesses come only from the dictated words (not the chat markers), and finding our place in the transcript ignores punctuation, so a comma the model adds no longer loses it. Guess size is all-or-one: 32 tokens after a hit, 1 after a miss, because on this Mac checking 8–33 tokens costs the same (~120 ms) while 1–2 costs a plain step (~45 ms).
- Verified: all 42 comparison outputs identical to plain generation; mean 0.85 s → 0.63 s; 88 words 1.4 → 0.8 s, 117 words 3.6 → 1.85 s (plain was 4.8 s and 5.9 s). Memory test 0 MB growth.
- Tried and not shipped: a live draft that cleaned settled words while recording and served as guesses for the final pass. Outputs were identical but speed matched the improved lookahead (mean 0.64 vs 0.63 s), so it was removed rather than add background GPU work to every recording. Partial-recording transcripts have few sentence ends, so drafting had to cut by word count.

## 2026-12-01 — Faster long dictation (transcript lookahead)
- Changed: Polished mode no longer writes the reply strictly one token at a time. Most cleaned text copies the dictation, so the app guesses the next 16 tokens from the transcript and the model checks them in one step, keeping the part it agrees with. Output is the same text plain generation writes.
- Verified: 42-case comparison (two new long dictations added): all 42 outputs identical to plain generation, 41/42 pass (same "Me and Sarah" miss). Mean 1.18 s → 0.85 s; long takes 4.8 → 1.4 s (88 words), 4.3 → 2.8 s, 5.9 → 3.6 s (117 words). Memory test: 0 MB growth, 20 takes in 19.2 s.
- Found: the reported slowness was not the old memory leak (GPU cache stayed at 0 MB over 13 days). Long takes are slow because the model rewrites every word, at about 20 words per second; the Mac's full swap (7.8 of 8 GB) adds variance.
- Remaining: each check step costs about 3 single-token steps on the pinned MLX version, and edits that insert punctuation make the guesses lose their place, so very long takes are still several seconds.

## 2026-11-17 — Polished mode: model decides, not rules; upgrade to Qwen3 8B
- Changed: Polished mode sends the raw recognized speech to the model with instructions and worked examples. The model now owns grammar, numbers, lists and paragraphs. Removed the regex list detector, spoken-correction and grammar pre-passes, paragraph splitter, filename rules and the 14-check validator that threw away good model edits (the cause of "the 1st part"). Regular mode is unchanged, and Polished falls back to it.
- Changed: switched the model from Qwen3 4B Instruct to Qwen3 8B after a 40-case comparison (4B, 8B, Gemma 3 12B). The fixed instructions are cached between takes, so 8B averages about 0.95 s per take. The waiting limit now grows with length (3 s + 50 ms/word, max 12 s) instead of a flat 4 s.
- Verified: comparison on this Mac (M5, 24 GB): old pipeline 22/34; new 8B 39/40 (mean 0.95 s, max 4.2 s); details in `docs/DICTATION_QUALITY.md`. Full suite with model opt-ins passed; memory test growth 36 MB with an empty buffer cache.
- Remaining: casual "Me and Sarah were" is kept rather than rewritten. Live microphone use not yet re-checked after install. The first Polished take after the update waits for a 4.6 GB model download. The old 4B model (2.1 GB) is still cached in `~/Library/Caches/models` for rollback.

## 2026-11-16 — Fix the multi-day slowdown (GPU memory buildup)
- Changed: the polish model's GPU buffer cache is now capped at 128 MB and emptied after every take. Before, MLX kept every freed scratch buffer "for reuse" with no practical limit. After 7 days the app held 17 GB of GPU memory on a 24 GB Mac, which pushed the system into 17 GB of swap and slowed every stage, including polishing past its 4-second budget into the rules fallback.
- Changed: each polish logs `polish_gpu_memory active_mb=… cache_mb=…` (no dictated text) so any future buildup shows up in the logs.
- Verified: new `PolishMemoryTests` (real Qwen3 4B, 20 takes of varied length). Before the fix the cache grew from 712 MB to 4,078 MB (+3.4 GB). After it, growth was 0 MB, with the 20 takes slightly faster (28.7 s vs 30.9 s). Full suite with model opt-ins passed (61 core, 18 integration, 3 opt-in skips), plus the packaging test. Installed build `20261117T004222Z`; fresh footprint 2.2 GB.
- Remaining: multi-day behavior can only be confirmed by real use. Check with `footprint $(pgrep -f VoiceType.app/Contents/MacOS)`; it should stay near 2–3 GB.
- Next: Polished cleanup still relies on regex list and grammar passes that override the model (see the 2026-11-16 research notes in the session). A redesign is pending the user's decisions.

## 2026-11-03 — Lists and recognition language
- Alternate spoken list introductions format correctly. Added an Auto/English/Russian recognition-language preference.

## 2026-10-28 — Polished quality update
- Switched the editor to Qwen3 4B Instruct, a rebuilt Parakeet encoder, fact/boundary validation, filename and quotation handling, duration repair, and spoken-list formatting. Details in `docs/DICTATION_QUALITY.md`.

## 2026-10-06 — Reliability repair
- Session-owned recording, deadline-bounded polishing, guarded paste, stage timing logs, start-cue lag fix, transactional install to `/Applications`. Removed the old 5-minute model keepalive timer.

## 2026-02-10 — Post-inactivity slowdown attempt
- Added a keepalive timer to stop macOS paging the model out after idle. It treated the symptom; the real cause was the uncapped GPU cache fixed on 2026-11-16.

## 2026-02-04 — Initial app
- Menu-bar dictation with Fn hotkey, Parakeet recognition, Regular and Polished modes, auto-paste.
