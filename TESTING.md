# Heiko Translate — Test Plan

The point of this document: **catch bugs before they reach a human tester.**
Every rule in SPEC.md §5 gets a test. Manual testing is the last step, not
the first.

## Test levels

| Level | What it checks | Needs a person? | Needs the phone? |
|---|---|---|---|
| L0 — Tooling | The build-number pipeline survives failure midway | No | No |
| L1 — Logic | Turn/alignment rules in isolation | No | No |
| L2 — Protocol | The live API behaves as we assume | No | No |
| L3 — Replay | Recorded audio through the real pipeline | No | No |
| L4 — Device | Mic, speaker, echo, feel | Yes | Yes |

**Rule: L1–L3 must all pass before asking for L4.**

---

## L1 — Logic tests (no network, no audio)

Turn routing is pure decision-making in
`HeikoTranslate/Models/TurnLogic.swift`; endpoint and timer ownership are
pure in `HeikoTranslate/Models/TurnCoordinator.swift`. Their tests exercise
**those real types** via `@testable import HeikoTranslate` — never a
re-implementation inside a test file (a mirror copy passes forever while the
app regresses; we made that mistake once).

Run:

```
Tools/l1.sh
```

Use the script rather than calling `xcodebuild test` by hand. It asserts that
a **non-zero** number of tests ran and all passed — a scheme that builds no
test target exits 0 and is otherwise indistinguishable from a green suite.
`-quiet`, which the old inline command passed, hides the "Executed N tests"
line that is the only proof the suite ran at all.

`deploy.sh` runs it before it bumps the build number, and `release.sh` runs it
before it archives. CI runs it on pull requests (against the preview merge)
and on merges to `main` (restored 2026-08-10; it was main-only since
2026-08-08). Running it locally before opening a PR and stating the count in
the PR body is still the rule — the CI run is what a reviewer checks that
stated count against.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.1 | de↔en, the partner language spoken; the home session translates | Translator = home session; bubble = LEFT with the home translation | R2 |
| L1.2 | de↔en, the home language spoken; only the partner session translates | Translator = partner session; bubble = RIGHT | R2 |
| L1.3 | German home against every partner in the v1 set, both directions; and en↔es, a non-German home | Each side lands correctly | R2 |
| L1.4 | A third language (neither side of the pair) spoken | Translated by the home session like any foreign speech: LEFT | R2 |
| L1.5 | — | Retired: described the pre-pair design, where German followed the last language heard. No test carries this ID | — |
| L1.6 | — | Retired: the pre-pair default partner. No test carries this ID | — |
| L1.7 | One utterance, both finalize paths fire | Exactly ONE bubble emitted | **R1** |
| L1.8 | No translation yet (absent or whitespace-only) | NO bubble, and the R1 latch stays open so the turn commits when it arrives | **R3** |
| L1.8c | Nothing said (whitespace-only original) | NO bubble | **R3** |
| L1.9 | Turn ends | All per-turn state cleared: settle, translator, direction, commit latch | R1 |
| L1.10 | — | Retired with the pre-pair design. No test carries this ID | — |
| L1.11 | — | Retired: "partner memory" does not exist with an explicit pair. No test carries this ID | — |
| L1.12 | Unrecognized language code (live: "ja" for English) | Casts no global vote; a real code still settles | R2 |
| L1.13 | Codes settled on the partner language, the home session never translated | THE CODES-VETO: no bubble, rejected as `codes-veto` rather than committed to a guessed side | R3 |
| L1.14 | Whitespace around text | Trimmed | R3 |
| L1.15 | Codes re-announce the previous turn's language ≤2.5s after it ended | Ignored; a different language counts (fast reply, R4) | **R2** |
| L1.15b | `endTurn` on a turn that heard nothing | Arms no grace window | R2 |
| L1.16 | Sessions disagree on the transcript | Translator session's transcript wins | R5 |
| L1.17 | Opening detection burst unanimously wrong, corrected ~1s later | Plurality after the settle window wins | **R2** |
| L1.18 | — | Retired: there is no plurality fallback in `commit`, which reads only a settled language; a turn whose codes never settle is judged on the outputs alone. No test carries this ID | — |
| L1.19 | Stray code long before real speech | Stale tally expires; settle window stays intact | **R2** |
| L1.20 | Codes claim German but the German session translated substantially | Session behavior beats the codes: LEFT, German translation | **R2/§3.1** |
| L1.21 | — | No test carries this ID in the current tree (it named a per-language session behaviour table) | — |
| L1.22 | German session emits a false start ("Ich") next to full partner output | Not a translation: turn commits as German | **R2** |
| L1.23 | Partner sessions translate first (English echoes!) | Proves nothing until German stays silent ~1.2s | **R2** |
| L1.24 | Codes settled foreign while only the partner session output (echo) | noteOutputs refuses homeSpoken — echo audio must never play as a translation | **R2/R6** |
| L1.24b | Home codes settled, confirm window elapses with NO new event | Late time-only re-check still resolves homeSpoken (recheck clock) | R4 |
| L1.25 | Stragglers settle the wrong language during silence, real speech votes unanimously against it | Three consecutive contradictions overturn the poisoned settle; the turn commits | **R2/R4** |
| L1.25b | Normal alternating lying codes (en,de,en,de) after a settle | Never three consecutive — the settle holds | **R2** |
| L1.26 | Spoken number: home translation "14 Euro" (7 chars), codes settled foreign | Floor waived when codes corroborate — commits LEFT | **R2/R4** |
| L1.26b | Tiny home output, codes unsettled or settled home | Floor holds — false starts still can't decide a turn | **R2** |
| L1.29 | Pick the home language on the PARTNER wheel (sides collide) | Sides swap and the pair applies **exactly once** | **R8** |
| L1.29b | The same colliding pick on the HOME wheel | Symmetric observer, also exactly one apply | **R8** |
| L1.29d | An ordinary non-colliding pick | Still applies once — the fix must not silence real changes | **R8** |
| L1.29e | Every language picked on either wheel | The pair is never left with both sides equal (SPEC §4.4) | **R8** |
| L1.34 | A 2-2 vote across the settle window | No settle — a tie is not broken by enum order | **R3** |
| L1.35 | A turn containing only partner output | Still ends a turn, so the straggler grace is armed | **R3** |
| L1.36 | A commit that rejects | No direction and no translator left behind | **R1/R2** |
| L1.37 | Home output arriving after the commit | The committed side is final | **R1** |
| L1.38 | Another language's codes inside the straggler grace | They count — a reply is not a straggler (intended) | **R3** |
| L1.30 | Reconnect timer armed before a mute, fired after the unmute | Inert — must not replace the session that succeeded it | **R7/R8** |
| L1.30b | A superseded session's late event | Cannot act as its successor (no early mic open) | **R4** |
| L1.30c | Any event or timer from a stopped run | Nothing from it is current | **R8** |
| L1.30d | A `nil` token, including against a cleared registry | Never current — `nil == nil` must not validate | **R7** |
| L1.30e | One language reconnects | The other language's in-flight work is untouched | **R7** |
| L1.30f | A token used for a different language | Not current | **R7** |
| L1.31 | Short home translation beside a LONG partner echo, codes settled foreign | Committed — corroboration rescues it below the ratio floor | **R2/R4** |
| L1.31b | 3-char false start beside a full echo, codes settled foreign | Still rejected — the absolute floor holds | **R2** |
| L1.32 | An error is showing before the first successful start | The "tap to speak" hint is suppressed, and returns when it clears | **R8** |
| L1.33 | A turn commits after an earlier deferral | The wait budget resets for the next turn | **R1** |
| L1.33b | Each rejection reason in turn | Only codes-veto / no-translation wait; the rest give up | **R3/§5.1** |
| L1.33c | Repeated recoverable rejections | Bounded at 3 waits (~6s), then gives up and resets | **R8** |
| L1.33d | Teardown mid-wait (mute, stop) | Budget cleared, next run not starved | **R8** |
| L1.33e | Reasons carrying interpolated detail | Matched by substring — exact matching would never wait | **R3** |
| L1.41 | "14 Euro" (7 chars) beside a 26-char echo, codes settled foreign | Committed — the measured case #23 was filed for | **R2/R4** |
| L1.41b | Short corroborated output with an echo and without | Floor applies only beside an echo; "Ja"/"Nein" survive alone | **R2** |
| L1.39 | Each connection quality | Severity tracks the quality, not the copy's spelling | **R8** |
| L1.40 | Interruption-ended options, with and without `.shouldResume` | Parsed exactly — recorded in the log, not obeyed | **R7** |
| L1.41c | Interruption arms a resume, the user starts by hand, it ends | Exactly ZERO automatic starts — the tap owns the session | **R7/R8** |
| L1.41d | An armed resume, iOS withholding `.shouldResume` | Resumes anyway, exactly once; a repeat trigger does nothing | **R7/R8** |
| L1.41e | A resume that failed, then one that started, then a manual tap | Only a started resume speaks; informational; cleared by the tap | **R8** |
| L1.41f | Muted / warning / notice in every combination | One slot, one explicit precedence | **R8** |
| L1.42 | Permission granted in Settings, app returns | The denial clears and the button starts listening again | **R8** |
| L1.43 | The German string set | Exactly the reviewed wording, asserted on the real values | **§4.3** |
| L1.44 | Every language set in the v1 set (§3.0) | Complete, keeps its number placeholder, and none is still German | **§4.3** |
| L1.45 | Six wheel notches, then the sheet is dismissed | Six persists, NO restart while the sheet is open (not even after a delay), ONE on dismissal | **R7/#1/#146** |
| L1.45b | The sheet is dismissed on the pair it opened with, including after scrolling away and back | No restart — a value scrolled past is not a value chosen | **R4/#146** |
| L1.45c | A language change while nothing is listening | No restart; the choice still persists for the next start | **#146** |
| L1.75 | Crossed codes, settle on the partner, BOTH sessions produced a transcript | Refuses: no bubble, no direction, `abstained` set | **#125/#152** |
| L1.75b | The same refusal | Typed, not matched on the log string (#28) | **#152** |
| L1.75c | No translation from either session | NOT an abstention — still retried by the deferral machinery | **#152** |
| L1.75d | An ordinary agreed turn | Commits normally; never refused | **#152** |

The witnesses the routing failures needed were already in the turn (2026-09-08;
#150, #137, #125, #128). Four device failures, one shape: the turn went to the
wrong side or to no side while the sessions' own per-session votes and outputs
held the evidence to route it. Each case below is a logged vote sequence and
output shape with the words replaced; each drives the real `TurnLogic` and
failed before its rule landed. The rules, in `TurnLogic`: `concordantHomeEvidence`
(the pooled codes settled home AND each session's own votes say home — two
independent witnesses, which outrank the home session's output where L1.20's
single witness does not), `thirdLanguageSettleOverruled` (a settle on a
language in neither side of the pair is proof the pool is corrupt; the partner
session's own reading routes the turn), and `partnerEchoedForeignSpeech` (the
partner session repeating its own transcript while the home session heard the
partner language is foreign speech echoed, not a translation — the #75 echo
test, on the other side, gated the same way). `homeFunctionWords` loses `war`
and `den`, both English nouns, and `des`, the French article; L1.105 holds
the list against English, Spanish and French function words. Both overrides
ask for content as well as codes — the partner's output must be a
translation, not an echo of its own transcript — because #125 measured both
sessions hallucinating one wrong language together.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.102 | #150's turn: settled home after an overturn, partner votes home ×9, home session home 5 against 4, the home session's output a near-echo at 0.571 | RIGHT, with the partner's translation — two witnesses outrank the size ratio | **R2/§4.1** |
| L1.102b | The same turn streaming | The live line never crosses to the foreign side; it resolves home after the confirm delay | **R3/#150** |
| L1.102c | L1.20's shape: a home settle from the home session alone, no partner reading | Still LEFT — one witness does not outrank a real home translation | **R2** |
| L1.102d | Concordant home codes over a partner that is echoing its own transcript | Still LEFT — codes both sessions can hallucinate together are not enough without the content; the home translation decides | **R2** |
| L1.103 | #137's turn: crossed votes, settled home on the opening votes, home output empty, partner output the English input verbatim | No bubble; `no session produced` (recoverable, the deferral waits); not an abstention | **R3/#137** |
| L1.103b | The same turn streaming past the confirm delay | Direction stays undecided — home-session silence proves nothing beside an echo | **R3/#137** |
| L1.103c | A home sentence of names ("Apple, Google, Netflix und Amazon …"), 0.86 overlap, home session heard home | Commits RIGHT — the gate is the home session's reading, not overlap | **R2** |
| L1.104 | #125's turn: home session votes `ko` ×12, partner session votes home ×11, pool settled `ko`, both outputs full length | RIGHT, with the partner's translation — the corrupt pool yields to the partner's reading | **R2/#125** |
| L1.104b | A neither-side settle with no partner reading for home | Still vetoed — nothing on screen could be trusted | **R3** |
| L1.104c | A neither-side settle, partner votes home, partner output an echo of its own transcript | Still vetoed — codes plus content, or nothing | **R3** |
| L1.105 | `homeFunctionWords(for: .de)` | Disjoint from English, Spanish and French function words (`war`, `den`, `des` gone); the measured corpus words stay | **#128** |
| L1.105b | "They went into the den and the war was over." translated correctly | Does not read as home speech | **#128** |
| L1.75e | Crossed codes with a HOME settle | Untouched — the measured #75 rescue still commits | **#75** |
| L1.75f | A turn that abstained, then the next turn | The flag does not outlive its turn | **#152** |
| L1.76 | A refused turn reaches the screen | The reader is told what to do, severity `.info` | **#152** |
| L1.76b | Home language is Spanish | The instruction follows the HOME language | **#152** |
| L1.76c | Muted while a refusal is showing | `Mikrofon pausiert` still owns the slot | **#28/#152** |
| L1.76d | Every home-capable language | All six sets carry the string | **#152** |
| L1.77 | The deferral ladder runs out | `.giveUp` — also an unresolved turn, also asks for a repeat | **#139/#152** |
| L1.77b | A turn with no transcript from any session | Asks for nothing; a quiet room stays quiet | **#152** |
| L1.77c | One session heard, the other went mute | Enough — the other person did speak | **#139/#152** |
| L1.46 | A cold launch, before any tap | Glyph reads muted, notice stays silent — two rules, disagreeing on purpose | **R8** |
| L1.46c | Every combination of listening / launching | The glyph is muted whenever nothing is running; `hasEverStarted` does not enter into it | **R8** |
| L1.47 | A fresh install, no stored settings | Opens ME: German, YOU: English | **§4.1** |
| L1.46b | Every combination of listening / launching / has-started | Muted needs a session the user started — the other seven are not | **R8** |
| L1.47 | The measured #75 replay: a full-length round-trip echo, codes settled on the PARTNER | RIGHT via the partner session — echo disqualified, veto yields | **R2** |
| L1.47b | The same echo with codes settled on HOME (the referee-log pattern) | RIGHT — there the ratio path alone was the failure | **R2** |
| L1.47c | A one-token identical output ("Navigator") | Still a translation — cognates, numbers and names stay LEFT | **R2** |
| L1.47d | A third language's long translations in both sessions | LEFT via home — a real translation shares no tokens with the heard text | **R2** |
| L1.47e | Codes settled on a language in the set that is NEITHER side (es on a de↔ko pair) | Still vetoed, because no session translated into the reader's language. A language OUTSIDE the set produces an unmapped code, which casts no global vote (L1.54b) and so never reaches this veto | **R3** |
| L1.47f | A partner output that is itself the echo, or a settle with no partner-session votes at all | Veto holds — the yield needs positive evidence that HOME was spoken, not a plausible-looking translation | **R2/R3** |
| L1.47g | `noteOutputs` on the same #75 data | homeSpoken after the confirm window — streaming and commit agree | **R2** |
| L1.47h | Both sessions misread half the German, crossed (after-run 1) | RIGHT — the union echo test sees the round trip for what it is, and the crossed per-session votes carry the yield | **R1/R2** |

Routing on per-session evidence (#83/#84, 2026-08-10). The tell is no longer
token overlap — which was letting plurals and apostrophes decide who spoke —
but WHO reported which language. `noteInputLanguage` now records the
reporting session, and a yield needs the partner's own reading to corroborate
that home speech happened.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.48 | An English paraphrase-echo of English speech (#83's five-row table) | All five drop — before the fix, three committed the partner's speech as Heiko's | **R2** |
| L1.49 | A genuine home translation that preserves names: 0.80 token overlap, codes settled | Commits — names and numbers surviving translation are what a CORRECT translation looks like | **R2** |
| L1.49b | The same turn with the codes not yet settled | Commits — the shipped rule resolved home-spoken off the partner echo and put the foreign sentence in Heiko's bubble | **R1/R2** |
| L1.50 | Run 6's real event order: the echo prefix arrives before the votes that expose it | The provisional foreign direction clears and re-derives instead of latching | **R2** |
| L1.51 | Four output tokens judged against ONE heard token | Not an echo — the token floor is two-sided, as documented since #75 | **R2** |
| L1.54 | One stray partner vote for home against a fresh foreign settle | Veto holds — corroboration needs a quorum, a lone stray is not testimony | **R2** |
| L1.54b | A quorum of home votes amid a run of unmapped codes ("ja"/"pt") | Veto holds — unmapped codes are competing testimony from the same witness | **R2** |
| L1.55 | Partner-home votes from a dead context (gap > `voteExpiry`) | They expire with the global tally — stale evidence cannot lift a fresh veto | **R2** |
| L1.56 | A provisional homeSpoken, then a late foreign settle arms the veto | The direction clears — `translator` must not keep naming the partner session | **R1/R2** |
| L1.57 | Run 6 interleaved exactly as the service sees it, `noteOutputs` re-run per code | provisional-foreign → cleared → homeSpoken; streaming and commit agree | **R2** |
| L1.58 | Two mapped home codes from the partner session | Session-local noise — not enough to override a settled foreign veto | **R2** |
| L1.59 | A partner-home quorum that arrives only AFTER a real foreign verdict | No override — the #75 signal is evidence that helped FORM the settle | **R2** |
| L1.60 | Crossed evidence whose quorum completes after the partner-language settle | Still valid — the partner had already testified HOME before that settle formed | **R2** |
| L1.61 | A settled stale context, not merely an unsettled tally | Expires as a whole, per-session evidence included | **R2** |
| L1.62 | A provisional translator with PCM already queued | No playback — irreversible audio needs a committed turn, not a guess | **R1** |

A home settle **backed by the full crossed shape** outranks the home session's
output (build 2.3.48 device evidence, 2026-08-10). The codes settled on HOME
and the partner session's own votes agreed, yet `noteOutputs` consults
`homeIsRealTranslation` first and its size ratio kept reading the home
session's streamed echo as a real translation: the direction flipped six times
in four seconds while the speaker was still talking. The bubble was still
correct and no audio played early — the committed-audio gate held — so this
was a live-line defect, not a wrong-side one. Below `echoMinTokens` (4) an
echo prefix cannot be *detected* as an echo, so the early streamed chunks fall
straight through to the ratio.

**The settle is not a second witness.** `spokenLang` comes from a pooled tally
that already contains the partner session's votes, so "settled home + partner
says home" can be one noisy session counted twice. Independence comes from the
HOME session's own reading, which partner noise cannot forge — hence the full
crossed shape, each session reporting the other's language by its own
plurality and quorum. L1.64e is that lesson; it was a wrong-side commit in
review of #47, not a hypothetical.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.64 | The measured 2.3.48 code sequence, then both outputs streamed word by word | Never reads foreign, settles the side once — the reproduced flip was 3 oscillations in the first 3 chunks | **R2/R3** |
| L1.64b | `commit` on that same state | RIGHT/home via the partner session — live line and bubble cannot disagree (L1.47g's doctrine) | **R2** |
| L1.64c | L1.20's shape: codes settled home, **no** partner votes, a substantial home translation | LEFT — the crossed shape never forms, so session behaviour still beats the codes | **R2** |
| L1.64d | A foreign settle | Unaffected — the existing veto and its narrow crossed yield still govern | **R2** |
| L1.64e | An ordinary foreign turn where the partner session alone emits a quorum of stray home codes | LEFT via the home session — one session cannot be its own corroboration, even though it carries the pooled settle too | **R2** |

Speech end, mic-aware (#21 precedent, 2026-08-10). `SpeechEndPolicy` is pure,
so L1 and the L3 harness run the same rule the app runs. The transcript-idle
timer proposes; the microphone disposes. `TurnCoordinator` makes that
confirmation a hard gate for **every** finalization path, and stamps timers
with the turn they were armed for.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.52 | The idle timer fires 148ms after a loud mic buffer, speaker mid-sentence | Release defers — the mic outranks a lagging transcript | **R5** |
| L1.52b | The same turn once speech genuinely ends | The deferred release proceeds | **R5** |
| L1.52c | A normal quiet release (≥1s since any loud buffer) | Zero added latency — release stays on the original schedule | **R5** |
| L1.52d | No loud mic buffer this session (silence, or a dead route) | The gate holds nothing | **R5** |
| L1.53 | A restaurant-loud room — babble the RMS floor was never calibrated against | Defers only to `maxMicExtension`, then degrades to the OLD behaviour | **R5** |
| L1.53b | A breath pause with speech resuming into the deferral | Stays deferred until the speaker actually finishes | **R5** |
| L1.73 | Transcript and translation are quiet, but `SpeechEndPolicy` has not confirmed the endpoint | No commit and no release — silence in model text cannot interrupt a still-speaking person | **R3/R5** |
| L1.73b | A new transcript after the endpoint was confirmed | The turn re-opens; the earlier confirmation cannot finalize it | **R3/R5** |
| L1.73c | A timer from a reset turn fires after the next turn begins | Inert — it cannot finalize the new turn | **R1/R3** |

Session lifecycle (#1, 2026-08-10). The flags `close()` writes on the main
thread and the URLSession callbacks read on the delegate queue are one pure
value now (`SessionLifecycle`), guarded by a lock in the class; the
decisions that read them are mutating functions, so the interleavings run as
L1 cases. Verified fail-first: with the exactly-once latch neutered, L1.70b
fails in all six orderings.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.70 | An intentional close racing the task-completion callback | Quiet — our own close must never read as server-initiated and trigger a reconnect nobody asked for | **R7/R8** |
| L1.70b | One pre-handshake failure observed by the setup send, the receive loop AND the completion, in every order | Exactly ONE `.error` — three reports burned the whole 3-attempt retry budget on one transient refusal | **R7/R8** |
| L1.70c | goAway close / abrupt drop / noise after close or after open | Planned close, unplanned close, and quiet respectively — the pre-#1 classifications, preserved and now atomic | **R7** |
| L1.70d | A failure landing with intent recorded but the transport not yet marked closing | Expected-close noise — intent alone suffices, and the class records both under ONE lock acquisition | **R7/R8** |

Text size (#12, 2026-08-11). The untouched state is the SYSTEM size: the
old default forced `.large` at the app root, replacing the system Dynamic
Type environment — including the accessibility categories the slider cannot
express. `TextSize.override(for:)` is pure; the behavioural halves were
verified on the simulator per the #43 precedent (fresh install of this
build, `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXL`
plus the demo transcript): the system size visibly reaches the transcript
with no override, and an explicit `-settings.textSizeStep 0` renders the
same transcript at xSmall despite the AX setting. The modifier is one
`transformEnvironment`, deliberately not an `if let` around the content: the
conditional's branch flip on the first slider touch would hand `ContentView`
a new structural identity and recreate its `@StateObject` — the live
conversation — mid-use (caught in review of the first draft). That
one-identity property is SwiftUI structure, not reachable by a unit test;
stated here rather than left implied, per the L1.43 precedent. Both
simulator checks were re-taken after the rewrite.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.72 | A fresh install (the sentinel default) | NO override — the system size, accessibility categories included, flows through | **§4.1/a11y** |
| L1.72b | Every explicit slider notch, and out-of-range persisted values | The chosen override, clamped — a stored integer outlives notch-count changes | **§4.4** |
| L1.72c | The thumb position while the system is in charge | The notch nearest the current system size; accessibility categories clamp to the last notch | **§4.4** |

Per-script floors (#29, measured 2026-08-11). The output-substance floors
are per home language now — `TurnLogic.floors(for:)` — calibrated by
`Tools/floor_measurement.py` on the Swift wire path (60 probes, the table
committed at `Tools/measurements/floors-2026-08-11.json`). Korean loosens
(2/3 and ratio 0.34); the Latin homes measured safely above the baseline and
keep the German values, whose binding constraint is the false-start corpus
only German has. The campaign also measured Chinese (2/3, ratio 0.23), which
left the language set on 2026-08-18 (SPEC §3.0): Korean is the only dense
script left, so it carries these rows on its own now, and the zh numbers stay
in the committed table rather than in the code. The loosen-only doctrine is itself
a test. One campaign exclusion, recorded in the table: a ~300ms utterance
("Ja.") never engages the model at all — a VAD floor, not a length fact.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.74 | Every language's floors vs the German baseline | Loosen-only, and the Latin homes keep the baseline exactly | **#29** |
| L1.74b | An 8-char ko translation against a 22-char echo (ratio 0.36), codes LYING home | Counts as a real translation and beats the codes (the L1.20 doctrine), where the baseline 0.4 handed the turn to the lying codes, which is the wrong side. The case sits inside the 0.34 to 0.4 gap on purpose: that gap is the whole of what the per-script floor buys | **R2** |
| L1.74c | The decisive path, densest script: 1 char alone vs a 3-char real answer | 1 stays a false start; 3 stands, which the baseline 8 swallowed | **R2/R4** |
| L1.74d | A ko short answer through commit under settled foreign codes | Shape coverage, labelled as such: the settled-codes route admits these regardless, and the discrimination lives in the rows above | **R2** |

The language set (SPEC §3.0, 2026-08-18). Four languages, fully
interchangeable, so six pairs in both orders. This section replaces the
partner-only one that stood here: #30's Tagalog and Vietnamese were
selectable as the partner and refused on the home side, enforced by four
gates over `canBeHome`, and both languages left the set together with French
and Chinese. Every remaining language is a reader language, so `canBeHome`
and its gates are gone and L1.75/L1.75b with them.

What the narrowing created instead is a real migration. Shipped builds wrote
`fr`, `zh`, `tl` and `vi` into `settings.homeLang` / `settings.partnerLang`,
and this build cannot decode them, so #90's init repair, written as
defence-in-depth against a state no build could reach, is now a path that
runs on ordinary phones. It is also no longer home-side only: a retired
language is unusable on either side.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.75c | A persisted retired home (`settings.homeLang = "tl"`), fresh init | Repaired to the default home. Observers do not fire during init, so no binding guard can cover this path. The distinct-pair fix re-runs after the repair, and the STORE is repaired too, or it lasts one launch | **R8/§3.0/#90** |
| L1.75d | A valid persisted pair, and separately a retired PARTNER, through the same init | The valid pair loads unchanged in memory and in the store; the retired partner falls back and the fallback is written through | **§4.1/§3.0/#90** |
| L1.76 | `Lang.allCases`, and the retired codes | Exactly de/en/es/ko; `fr`/`zh`/`tl`/`vi` do not decode, and a stored one is told apart from nothing-stored | **§3.0** |
| L1.76b | Every ordered pair of distinct languages, seated on the real view model | All twelve seat: the set is fully interchangeable, neither side is privileged | **§3.0/§4.4** |
| L1.76c | Both settings columns | Both offer the whole set, minus only the language already on the other side | **§3.0/§4.4** |
| L1.76d | `UIStrings.of` for every language | Each owns a full set, so there is no fallback branch left for a gap to hide in | **§4.1/#6** |

The wheels, for VoiceOver (#14, 2026-08-11). Each language column is ONE
adjustable element; a swipe steps through the same displayed order the
wheel scrolls, writing the same `selection` binding, so the distinct-pair
rules apply unchanged. The element's presence, label
and value are verified by the LOCAL accessibility UI target
(`Tools/uitest-accessibility.sh`, deliberately outside CI — the CI-spend
decision stands; the target exists so the claim is verified, not assumed) —
the adjustable ACTION itself has no XCUITest trigger for custom
elements, so its behaviour stays pinned by the pure lap tests plus the
same-binding argument.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.73 | The excluding column's options, for every other-side choice | The other side is never offered, and never produced by any adjustment step | **§4.4/a11y** |
| L1.73b | A full adjustable lap, both directions | Every option visited exactly once, wrapping — one notch of the endless wheel | **a11y** |
| L1.73c | An empty option list, or a stored selection outside it | Safe: current pick kept, or first option — a persisted value outlives invariants | **R8** |

The revoked key (#9, 2026-08-12). The piece that makes revoke-first rotation
safe: after the pre-handshake retries exhaust, ONE REST probe asks whether
the key itself is dead, and only a body naming `API_KEY_INVALID` upgrades
the message from "try again" to the update sentence. The German sentence is
a candidate awaiting Georg's on-device check; the tap opens `APP_UPDATE_URL`
from Secrets.plist (absent in dev builds by design — the unlisted link must
not be committed).

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.76 | A response body naming `API_KEY_INVALID` (or the standard human message) | Verdict: revoked | **#9** |
| L1.76b | Quota exhaustion, a healthy body, a captive portal, garbage | Inconclusive — never "update the app" on a network problem | **#9** |
| L1.76c | Exhausted sessions + a probe that confirms revocation | `keyRevoked`, the reader-language update sentence shown, listening refused until updated | **R8/#9** |
| L1.76d | Exhausted sessions + an inconclusive probe | Generic messaging stands; nothing terminal | **#9** |

Resumed speech un-stops the turn (#83, 2026-08-12). Device finding: once
"speaker stopped" was set, the mic was never consulted again until commit,
so speech resuming in that ~2s window was half-committed, half-dropped, and
talked over. A loud mic buffer in the window now returns the turn to normal
listening; the regular end-of-turn clock re-governs, so a cough merely
re-runs the stop 1.2s later. Loudspeaker playback is gated out — an
echo-driven un-stop would hold turns open forever. Needs the device
re-validation the next phone session: the case-1 long-breath run should now
show `speaker resumed during the commit window` instead of losing words.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.77 | A loud mic buffer while stopped, no playback | The turn un-stops — the person is still talking | **R1/#83** |
| L1.77b | A loud mic buffer while our own translation plays | No un-stop — echo proves nothing | **#35/#83** |
| L1.77c | A loud buffer on a live turn | Nothing changes | **#83** |

The privacy-policy row (#91, 2026-08-12). App Review 5.1.1(i) requires the
policy link inside the app; the answer is a `Datenschutz` row on the
language sheet, beside the log row, labelled from `UIStrings` under the
reader-language rule (so the label went through L1.43/L1.44 like every
string), opening the ONE canonical URL the policy is published under —
the `www.` form, same as App Store Connect carries. The German label and
the extended mic usage-description sentence (naming the Google Gemini API,
5.1.2(i)) were approved by Georg on 2026-08-13; the sentence names the API
exactly as docs/privacy-policy.md does, so the permission dialog and the
published policy cannot describe the same transfer in two ways. Whether a
consent gate goes on top is the decision #91 stays open for.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.79 | The language sheet's source | Offers the policy link, labels it from `UIStrings`, and the destination is exactly the published `www.` URL | **#91** |

The direction decision, and the song-title flip (#32, 2026-08-14). Eight
device turns on build 2.4.52 were captured with a new `why:` diagnostic
(`TurnLogic.decisionSummary` plus the output lengths and ratio). Three
flipped to the foreign side, showing German-into-German nonsense in the
bubble's large line.

The discriminator is neither the settle nor the size ratio: five of the
eight settled on `en` and only three flipped, and every turn cleared the
0.40 floor. It is **what the home session produced**. On a flip the `de`
session TRANSLATED the English title and echoed the German tail — a half
translation, which `isRoundTripEcho` does not catch because too much
changed — so `homeIsRealTranslation` reads it as a genuine translation of
foreign speech. On a hold the `de` session echoed the whole utterance and
the guard fired.

L1.86–90 drive `homeIsRealTranslation` directly (it is pure, and it is the
branch the evidence implicates). Every string is reconstructed from the log
and each one's length matches that turn's recorded `outLen[...]`, so these
are the real values rather than plausible ones.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.86 | Home output half-translates the title, echoes the German (`home=46 partner=20`) | NOT a real translation — the speaker was German throughout | **#32** |
| L1.87 | The same, with a COMPLETE partner output (`home=46 partner=37`) | The same — rules out #115's truncation as the cause | **#32** |
| L1.88 | Home output is a full echo of the input (`home=40 partner=37`) | Not a translation; the turn stays home. The control: same words, same settle, opposite home output | **#32** |
| L1.89 | The same shape, a different title (`home=38 partner=35`) | Still an echo — not specific to one song | **#32** |
| L1.90 | Genuinely foreign speech, home session produces real German | STILL a real translation | **#83/#75** |

The clock seam (#153, 2026-09-08). Four L1 cases waited on the wall clock for
the service's real timers — `Task.sleep` of 0.8s, 4s (several times), 0.9s
and 1.4s — and under machine load the sleep lost the race: on 2026-08-18
`main` went red twice on a byte-identical tree, with `LateFragmentTests`
reporting a turn that did not commit, which is also what a genuine
turn-taking break reports. The service and the view model now read time and
arm timers through `TimerScheduling` only (`WallClock` in the app); a test
injects `ManualClock` and advances it, so the same timers the app arms fire
in due order on a virtual clock. Every decision rule already took `now:`
(`TurnCoordinator`, `SpeechEndPolicy`, `FinalizePolicy`) — the seam is what
lets the service hand them the same clock. The converted cases still drive
the real service; nothing timing-related is mirrored in a test file.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.95 | The service and view model sources | No `Timer.scheduledTimer`, `Task.sleep`, `asyncAfter` or bare `Date()` outside the seam — the scan that keeps the next timer from going back to the old way | **#153** |
| L1.96 | Timers armed out of order, one arming another as it fires | `ManualClock` fires them in due order, `now` at each timer's own instant, the chained one inside the same advance | **#153** |
| L1.96b | An invalidated one-shot; a repeating timer invalidated from its own body | Never fires; fires each interval until invalidated | **#153** |
| L1.97 | The shipping `WallClock` | Arms a real timer that fires on the main actor — the one deliberate wall-clock wait, 50ms against a 10s allowance | **#153** |
| L1.98 | The mic notice, on the clock | Stays up for its whole reviewed duration, dismisses on the clock, and a clear cancels the dismissal | **#5/#153** |

`ManualClock` delivers a body inline, and the shipping clock does not (#162).
`WallClock` queues the body onto the main actor once the timer fires, and
`invalidate()` cannot recall a body already queued. The notice dismissals called
an unqualified clear, so a notice raised in that gap was cleared by the previous
notice's dismissal. `DeferredClock` splits "the timer fired" from "the main
actor ran the body" so a test can act in between; each dismissal now clears only
the raise it was armed for.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.123 | A repeat request's timer fires, a second request is raised before the queued dismissal runs | The newer request stays up, and its own timer still takes it down | **R8/#162** |
| L1.123b | The same for the microphone-resumed notice | The newer notice stays up, its own timer still armed | **#162** |
| L1.123c | Both dismissals queued, both notices cleared by hand and raised again | The queued dismissals reach neither new notice | **#162** |
| L1.123d | `DeferredClock` itself | A body queued before `invalidate()` still runs; a timer invalidated before it fires queues nothing | **#153/#162** |

Audio windows in seconds (#131, 2026-09-08). `maxPendingChunks` (250) and
`maxReplacementChunks` (50) were chunk counts calibrated against a 64ms
chunk; the tap delivers whatever the hardware does, and the 2026-08-18
device logs count ~11 buffers a second. Both windows are now stated in
seconds (16s at launch, 3.2s across a reconnect), sized by `AudioWindow`
from the first buffer's frames and rate, and the measured chunk is logged
once per audio path. Until the first buffer the counts are the old ones exactly.

Once per audio path, not once per service (#158, 2026-09-16). The measurement
and both caps outlived the run that took them — the view model keeps one
service across every mute/unmute — so a second run on a smaller chunk kept the
first run's cap (38 chunks at 1024 frames and 48kHz is 0.8s across a
reconnect, not 3.2s) and never logged its own. Every run now starts from the
fallback caps with nothing measured. A rebuild within a run (#129's liveness,
#87's startup watchdog, #130's echo retry) installs a new tap that can sit on a
new route, so its first buffer measures again, like a converter rebuild; it
keeps the caps it has until then, because it can land while a replacement
queue holds speech that a fallback cap would cut.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.107 | 3.2s and 16s at 64ms, 21ms and 85ms chunks; a zero duration | 50/250 (the old constants), 150, 38; the fallback never divides by zero | **R4/#131** |
| L1.107b | The service told its chunk is 4096 frames at 48kHz, then a replacement window with 60 chunks | The rolling window holds 38 (3.2s), newest first; a later chunk report does not re-size the same path | **R4/#131** |
| L1.124 | Run one measures 4096 frames at 48kHz; stop; the same service starts again, then reports 1024 frames at 48kHz | Before run two's first buffer the caps are the fallback 50/250; after it, 150/750 — run two's own | **R4/#158** |
| L1.124b | A measured run whose tap stalls and is rebuilt (#129), then the rebuilt tap reports 1024 frames at 48kHz | The rebuild keeps 38 until the new tap reports, then re-sizes to 150/750 | **R4/#158** |

The microphone watched for the whole run (#129, 2026-09-16). The startup
watchdog (#87) asks only whether the first buffer arrived, so a tap that died
later — an engine configuration change after a route change, a hardware
reconfiguration — left the button reading as listening while speaking did
nothing. `MicLiveness` reads the buffer count once a second for the rest of the
run: two seconds without a buffer on a path that has delivered before is a
stall, rebuilt through the shared teardown, and two rebuilds that bring nothing
back give up through #87's existing path. An episode ends only after five
seconds of sustained health, never on a single buffer: a route that drips out an
occasional buffer, or a stray one from the torn-down tap, cannot reset the
ladder into rebuilding forever. Buffers, never loudness, so a quiet
room stays healthy.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.108 | No buffer has arrived on this run | Not armed — the startup watchdog owns a cold start | **#87/#129** |
| L1.108b | Buffers arriving every ~0.1s | Healthy, with no level involved at all | **#129** |
| L1.108c | Buffers stop | Rebuild at 2s, the rebuilt tap gets its own 2s, a second rebuild, then give up | **R8/#129** |
| L1.108d | Buffers flowing for 5s after a rebuild | Recovery reported once; the budget is back; a later stall starts a fresh ladder | **#129** |
| L1.108d2 | One buffer dripping in after each rebuild | Not a recovery — the ladder climbs and gives up rather than rebuilding forever | **R8/#129** |
| L1.108e | The real service with a live mic for 10s | Never rebuilt, through the startup checks too | **#129** |
| L1.108f | The real service, buffers stop mid-run, then return | One rebuild through the shared teardown, the player wired once, the run keeps going | **R8/#16/#129** |
| L1.108g | The real service, buffers never return | Stopped, `onMicUnrecoverable` exactly once, exactly two rebuilds, nothing left armed | **R8/#87/#129** |
| L1.108h | A stopped run | Not watched — a muted app is never rebuilt back to life | **R8** |

A buffer belongs to the tap that delivered it (#160, 2026-09-16). The tap hands
each buffer to the main actor in unstructured tasks, which checked only
`isRunning`. A buffer delivered just before its tap was removed — by a stop, or
by a rebuild — was still queued when the next tap went live, and was taken as
the new tap's: it satisfied the 0.5s startup watchdog, moved `MicLiveness`'s
stall clock, and was held and flushed as the new run's first speech. Each
installed tap now captures a generation by value; every install and every
teardown moves the current one on, and both hops drop a buffer from a
superseded tap before touching any state. These cases capture the block the
service installs and call it with a real `AVAudioPCMBuffer`, without yielding,
so the hops queue behind the stop or rebuild exactly as they would on device.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.125 | Run one's tap delivers a buffer; stop and start before its hops run; run two's tap is silent | Run two's 0.5s watchdog still rebuilds — the old buffer is not run two's first | **R8/#160** |
| L1.125b | The same stale buffer, then both of run two's sessions finish their handshake | Neither session receives it — the stopped run's audio is not the new run's speech | **#160** |
| L1.125c | The first tap's buffer still queued when the 0.5s watchdog rebuilds; the rebuilt tap is silent | The next check rebuilds again — the buffer is not the rebuilt tap's | **R8/#87/#160** |
| L1.125d | A live tap stalls and is rebuilt (#129); its last queued buffer lands 1.5s after the rebuild; the rebuilt tap is silent | The check at the rebuilt tap's full 2s threshold rebuilds again — the stale buffer does not move the stall clock | **R8/#129/#160** |

Echo cancellation shown and healed (#130, 2026-09-16). A failed enable stays
not fatal (L1.68d), and is no longer invisible. `startAudioIO()` reports every
outcome — the first start, both watchdogs' rebuilds, the retries — so the
warning cannot disagree with the audio path actually running. While it is off,
a background retry rebuilds the audio path on an escalating schedule
(3s, 10s, 30s, then every 60s, never giving up, since the app still
translates), but only between turns — no turn open, nothing playing, and no
speech-level sound in the last three seconds, since a turn only opens once the
first transcript comes back — so the microphone is never dropped under someone
who has just started speaking. The outcome is reported only once the whole
audio path is up, so a start that never ran shows no warning and a rebuild that
fails after enabling echo cancellation is not called a recovery. The warning shares the slot under the button: below "muted"
and a connection warning, above a transient mic notice. The German wording is a
candidate awaiting review.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.109 | A retry falling due | Runs only with no turn open, nothing playing, and no speech-level sound in the last 3s | **R4/#130** |
| L1.109b | Repeated failures | 3, 10, 30, then 60s forever; a recovery restarts the schedule | **#130** |
| L1.109c | The real service, AEC fails at start | Still running (L1.68d); the warning reported exactly once | **R6/R8/#130** |
| L1.109d | It keeps failing | Retries at 3s and 13s; still one warning for the episode | **#130** |
| L1.109e | A retry succeeds | Warning cleared; nothing retried afterwards | **R6/#130** |
| L1.109f | A retry due mid-turn | Waits for the turn to end, then runs within a second | **R4/#130** |
| L1.109g | The run stops | No retries after; nothing left armed | **R8** |
| L1.109h | A healthy start | Reports nothing | **#130** |
| L1.109i | The warning in the slot | Degraded tint, localized text; below muted and connection, above a mic notice; cleared on recovery | **§4.5/#28/#130** |
| L1.109j | Someone starts speaking before their first transcript opens a turn | The retry waits, then runs once the room has been quiet for 3s | **R4/#130** |
| L1.109k | A start that fails after echo cancellation failed | No warning reported, nothing retried | **R8/#130** |
| L1.109l | A retry enables echo cancellation but the engine then fails | Not reported recovered; the chain survives the throw and recovers when the whole path comes up | **#130** |

The mute-session watch is per run (2026-09-16). The reconnect from #139/#140 kept
its budget and its per-session content and ready clocks for the life of the
process: two mute episodes switched the watch off for that language until the
app was relaunched, and after a pause the previous run's last activity made a
session one second into a new run look a minute silent. Both are reset on every
`start()`, like the other watchdogs.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.115 | A pause between runs, then the partner's first transcript | The home session is not reconnected — it is one second into its run, not a minute silent | **R7/#139** |
| L1.115b | Run 1 spends both mute reconnects; run 2's home session goes mute | Run 2 reconnects it — the budget is per run | **R7/#139** |

The request to repeat has its own place in the slot (#161). "Nicht verstanden —
bitte wiederholen." shared the microphone-resumed notice's property, and with it
that notice's place below every warning: a turn abandoned while the connection
was degraded or silent — the likeliest time — was announced behind the warning,
and the announcement expired there. It now ranks above the warnings and below
"Mikrofon pausiert" (SPEC §4.5). These cases read `slotNotice`, the value the
view draws, off a real view model on a `ManualClock`.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.122 | A turn abandoned under each connection warning (degraded, silent, offline) | The slot shows the request to repeat | **R8/§5.1/#161** |
| L1.122b | A turn abandoned under the echo warning, then a connection warning on top | The request still shows | **R8/§4.5/#161** |
| L1.122c | The request up under a warning, a second warning arriving part-way | Visible for its whole duration, not shortened; then the warning shows through | **R8/#161** |
| L1.122d | The resume notice under a warning; a request, then a stop | The resume notice still yields; the stop clears the request and leaves nothing armed | **#28/#161** |
| L1.122e | Every occupant of the slot, pairwise | muted > repeat request > connection > echo > resume notice | **§4.5/#161** |

The third-language override needs evidence about the words (#159, 2026-09-16).
#156's override took a neither-side settle, the partner session's home votes,
and a partner output that is not an echo as proof of home speech. A genuine
translation of foreign speech is not an echo either, so one lying partner code
stream committed Spanish or Korean on the home side. The override now also
needs the partner session's own transcript to read as home-language text — two
distinct home function words (the #32 list). The measured #125 turn still has it;
a home with no measured list never overrules.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.126 | Spanish on de↔en, pool settled `ko`, partner codes vote German, partner translates into English | Not overruled: the neither-side veto stands, no side decided | **R2/R3/#159** |
| L1.126b | The same shape with Korean speech, streamed past the confirm delay | The live line never resolves home, and commit is not home | **R2/#159** |
| L1.126c | `readsAsHome` | German with two function words reads as home; Spanish, English and Korean do not; one word is not enough; a home without a list is inert | **#159** |

The crossed shape does not mean the speech was home (#177, 2026-09-17). Each
session naming the other side's language is the #75/#125 mis-hearing AND a
plain foreign turn whose partner session mislabels it; on device three English
turns in a row were refused — twice as the #125 abstention, once as the #137
echo — with the correct German translation produced and discarded each time.
`foreignSpeechWitness` separates the two by where the home language sits: in
the transcripts (home speech) or only in the home session's output (a
translation of foreign speech).

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.127 | Crossed codes, settle on the partner, foreign transcripts, a real home translation | Commits LEFT/foreign, no abstention | **R2/#177** |
| L1.127b | The same turn with the settle on home, the partner session echoing its own transcript | Commits LEFT/foreign — neither the crossed shape nor #137 buries the translation | **R2/#177** |
| L1.127c | The live line on that turn | Resolves `foreignSpoken` and stays there past the confirm delay | **L1.47g/#177** |
| L1.127d | Home speech in the same crossed shape (both transcripts German) | The witness is silent and the #75 rescue still commits HOME | **#75/#125** |
| L1.127e | Both sessions mis-hearing home speech into foreign words | Commits LEFT — the known limit, pinned; only an independent witness can separate it (#179) | **#179** |
| L1.127f | A three-word German prefix mid-stream | The witness stays silent until there are enough words to read; the live line resolves only then | **L1.64/#177** |

**Engines (2026-09-23).** OpenAI and Grok ride the same turn machinery as
Gemini, so what is new is below the session boundary: resampling, a language
read off the transcript, two wire dialects and the switch on the sheet
(ARCHITECTURE.md, "Engines").

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.128 | A 1600-sample tone resampled 16k→24k whole, and again in uneven chunks down to 1 sample | Identical output; 3:2 length ± the held-back seam sample | **OpenAI input** |
| L1.128b | A constant signal | Stays exactly constant | **OpenAI input** |
| L1.129 | A sentence in each of de/en/es/ko; a two-letter fragment; filler the recognizer calls Dutch or Polish | Each named correctly; the fragment abstains; filler votes one of the four or nothing (`languageConstraints` alone let `fi`/`id` through at L3) | **R2 witness / #125** |
| L1.129c | Short replies: "Ja, gerne.", "Danke.", "Yeah", "Thank you."; and "Ja", "Okay.", "Perfekt." | The first four vote their language; the last three abstain. Device, OpenAI: "Ja, gerne." landed LEFT under a 12-character minimum | **R2 / device 2026-09-23** |
| L1.134 | A bubble whose text opens with the previous sentence's "." or "?"; a Spanish "¿" | Stray punctuation dropped; "¿" kept | **device 2026-09-23** |
| L1.129b | English, then German after a pause longer than `utteranceGap` | The German votes `de`, not the English it followed | **R2 witness** |
| L1.130 | OpenAI setup and one audio chunk | Translation endpoint, bearer auth, `output.language` = target, audio sent at 24kHz | **OpenAI wire** |
| L1.130b | OpenAI's input/output transcript, audio, `session.closed` and `error` frames | A language vote ahead of the input transcript; `serverEnding`; `serverError` | **OpenAI wire / R7** |
| L1.131 | Grok cumulative transcript frames (`…updated` ×2, `…completed`) | Each word emitted once | **R1** |
| L1.131b | Two items, then `response.done` twice | Both items deleted once, with `turnComplete`; the instructions name the target | **Grok history** |
| L1.132 | `error` before ready, `session.updated` twice, `error` after | `error`, one `setupComplete`, `debug` | **R7/R8** |
| L1.132b | A Grok session with no key | An error naming the missing entry | **setup** |
| L1.135 | 10s of room noise, then one loud chunk | Nothing sent during the noise; the loud chunk goes out behind 1s of pre-roll, oldest first | **cost / R4** |
| L1.135b | Speech, a 2s pause, speech, then 10s quiet | The pause is sent whole; the tail is exactly the 4s hangover; less is sent than heard | **cost / R5** |
| L1.136 | One-session interpreter: reply audio before its words, then an English transcript; then a German reply | Held until known; delivered to the English side only; a `de` vote on both sides; the next reply routes to German | **R2 / one session** |
| L1.136b | A one-word reply ("Ja") | Held mid-reply, delivered to exactly one side at the reply's end | **R4** |
| L1.137 | Soniox tokens: a non-final, then originals + translations, then `<end>`, then a reply | Non-finals vote but add no text (voting only from finals left `de_pause`'s second sentence one vote, dropped by `staleCodeGrace`); final originals → transcript; translations → output + one voice stream per utterance and language; `<end>` ends the stream | **R1/R2 Soniox** |
| L1.137b | A translation token labelled outside the pair | Dropped | **R2** |
| L1.137c | A backend-labelled audio chunk at the hub | Straight to its side, no hub vote | **R2** |
| L1.138 | A same-language code 1s after a turn ends, on Gemini and on Soniox | Gemini drops it (straggler, `staleCodeGrace`); Soniox counts it and settles | **R4 / #177-era rule scoped** |
| L1.139 | A phone with an engine stored before the default changed; then a new choice | Moved to OpenAI Realtime once on Duo; the later choice sticks | **Duo engine default** |
| L1.133 | Engine changed twice while listening, then the sheet closed | Persisted at once, one restart on dismiss, survives a relaunch | **#146** |
| L1.133b | Engine changed and changed back; an unknown stored engine | No restart; falls back to the default | **#146** |

**A fix was attempted and reverted the same hour, 2026-08-14.** Lowering
`echoShareThreshold` from 0.6 to 0.3 turned L1.86/87 green, passed L1
219/219 and L3 89/89, and both `de_song_lead` fixtures committed
RIGHT/home. It was deployed to the device and dropped a real turn within
minutes.

"A boy named Sue is my favorite song by Johnny Cash.", spoken in English.
The `de` session translated it correctly — "Ein Junge namens Sue ist mein
Lieblingslied von Johnny Cash.", 60 chars, matching the turn's logged
`outLen[home=60]` — and the proper nouns Sue, Johnny and Cash survived, as
proper nouns do. Echo share: **exactly 0.300**. At 0.3 that read as an
echo, the home session was judged never to have translated, direction
never resolved, and the codes-veto dropped the turn four times. **No
bubble at all** — worse than the wrong-side bubble the change was meant to
fix.

That is #83's failure with a different sentence, and this file had already
named the shape: "Apple Google Netflix and Amazon" → "… und Amazon" scores
0.80 and is a correct translation.

**The lesson is about the kind of number this is.** A single overlap
scalar cannot separate the populations, because they interleave: a
half-translation shares the home FUNCTION words it left alone (*ist*,
*mein*), while a genuine translation shares the NAMES that survive it
(*Sue*, *Johnny*, *Cash*). 0.429 against 0.300 is not a gap — it is two
points, and any threshold between them is fitted to those two points.
Fixing #32 needs a discriminator over WHICH tokens are shared, not a
better cut-off.

**Measured 2026-08-14, both populations, real `echoShare`.** Genuinely
foreign speech was generated with the ENGLISH voice, because a German
speaker cannot produce this side: on device, ten English utterances spoken
by a German speaker were transcribed AS GERMAN by the de session
(`said[de]` empty on every turn, both sessions voting `de`), so the
`homeIsRealTranslation` branch was never even reached.

| utterance | share | truth |
|---|---|---|
| "Where is the train station, please?" | 0.000 | foreign |
| "A boy named Sue …" (device, L1.91) | **0.300** | foreign |
| "My favorite band is Queen …" | 0.364 | foreign |
| "And Sue is my favorite song …" | 0.375 | foreign |
| **"Apple and Google are both in California."** | **0.429** | **foreign** |
| "I watched Breaking Bad in New York …" | 0.500 | foreign |
| "Google, Netflix and Amazon." | 0.750 | foreign |
| **"We will rock you. ist mein Lieblingslied."** | **0.429** | **home** |
| "Happy Birthday ist mein Lieblingslied." | 1.000 | home |
| "We will rock you ist mein Lieblingslied." | 1.000 | home |

**The two 0.429 rows are the result.** Identical scores, opposite correct
answers. This is not a narrow gap to be split more carefully — it is a
proof that **no cut-off on this metric can be right about both**, which is
why the 0.3 attempt broke L1.91 the instant it fixed L1.86. Pinned by
L1.92, which asserts the collision rather than a direction. The
discriminator below is a separate signal and leaves `echoShare` unchanged, so
L1.92 stays green; it fails only if `echoShare` itself changes.

What distinguishes them is WHICH tokens overlap: the foreign rows share
proper nouns that survive translation (Apple, Google, Sue, Johnny, Queen),
the home rows share German function words the model left alone (*ist*,
*mein*). That is the signal a fix has to read.

**Fixed 2026-08-14 — by a different signal, not a better cut-off.**
`sharesHomeFunctionWords`: among the tokens the home output shares with the
input, how many are unambiguously function words of the HOME language. A
genuine translation of foreign speech cannot reuse them, because the input
had none; a partial translation reuses exactly those, because it left the
home-language part alone.

Measured over the ten labelled turns: **0 shared home function words for
every foreign turn, 2 for every home turn.** A gap with nothing in it,
which is what makes this a classification rather than a threshold — and
why it succeeds where every cut-off on `echoShare` provably fails.

The word list is admitted under `FillerWords`' rule: unambiguously a
function word of that language, not an English word, not a name. `in`,
`an`, `am`, `so`, `will`, `was`, `hat`, `die` are all excluded for being
English too — `in` in particular is shared by two of the FOREIGN turns.
German only; other home languages get an empty set and the rule is inert
for them rather than guessing.

L1.86/87 pass without their markers. L1.93 runs the whole corpus with each
turn's OWN `partnerHomeEvidence` (device turns logged it true; L3 foreign
turns do not produce it), and L1.94 states the rule directly. `echoShare`
and its 0.6 threshold are untouched, so the 0.80–1.00 echo population and
every #83/#75/#23 guard behave exactly as before.

One pre-existing acceptance recorded rather than papered over: `entities`
("Google, Netflix and Amazon.") scores 0.750 and would be misread as an
echo if partner-home evidence ever appeared on it. That is #83's known
0.80 case; verified identical with and without this fix.

L1.91 is the dropped turn, and it is the guard the next attempt has to
satisfy before anything else. L1.90 was meant to represent this case and
could not: its sentence shares no tokens at all, so it stayed green
throughout. L1.86/87 went back under `XCTExpectFailure` for the revert and came
out again with the function-word fix above; no `XCTExpectFailure` call remains
under `Tests/`.

The `interrupted` signal (#112, 2026-08-14). The spoken translation stutters
— a false start, then the corrected sentence — while the written bubble is
always right. Cause, established by reading the code rather than by
instrumenting: every audio chunk of a turn is held in `pendingOutput` and
**all** of them are played at commit, filtered only by RMS, so a rendering
the model abandoned is replayed before its replacement. The server says
when it abandons one — `serverContent.interrupted` — and that key sat in
`knownServerContentKeys` as "known-benign", read by nothing. It has been
arriving silently all along.

These rows pin the parser end only. **No behaviour changed**: nothing is
discarded yet, because `turnComplete` and `generationComplete` are
documented as unreliable on this preview model and `interrupted` may be
too. The diagnostic exists to answer that from a device log, since a frame
that is silently swallowed looks identical to a model that never sends one.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.80 | A `serverContent.interrupted: true` frame | Surfaces as `.interrupted` — reaching the orchestrator at all | **#112** |
| L1.80b | `interrupted: false` | NOT an interruption — read as a boolean, not as key presence, or the fix on top of this would discard good audio | **#112** |
| L1.80c | `interrupted` sharing a frame with an `outputTranscription` | Both survive — this is the shape the real frame arrives in | **#112** |
| L1.80d | `turnComplete`, a plain transcript, `setupComplete` | No interruption signalled, so a line in a device log means something | **#112** |
| L1.80e | The same interrupted frame | Not ALSO surfaced as `.raw` — it stays a known key | **#112** |

Verified fail-first: with the parser regressed to main's behaviour, L1.80
and L1.80c fail. L1.80b/d/e pass both ways by design — they pin invariants
that were already true and must survive the fix that comes next.

Commit diagnostics. Evidence only — these must never influence which
transcript `TurnLogic` commits.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.63 | The two sessions disagree on a number at commit | Both readings logged, in a deterministic order, so selection failure is distinguishable from shared mis-transcription | **diagnostic** |
| L1.63b | An active session with no text; a transcript carrying quotes and newlines | Every active session logged and escaped, so no transcript can forge a log line; a non-active session's stale input is excluded | **diagnostic** |

The replacement window (#15, 2026-08-10). On every renewal — the routine
goAway after ~9 minutes, or an abrupt drop — the fresh WebSocket used to be
fed mic audio before its own `setupComplete`, because the sending paths
selected on "not dead" and `reconnect` never cleared readiness. Sessions are
faked at the `LiveTranslationSocket` seam; a fake's events take the shipping
route into the handler, registry token check included. Verified by
reintroducing the original selection: all four cases fail.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.67 | A goAway renewal, mic open, speech continuing | The replacement receives NOTHING before its own setupComplete, then the held chunks exactly once, oldest first, then live; the other side of the pair streams uninterrupted | **R7/R4** |
| L1.67b | An abrupt drop, including the cooldown before the reconnect exists | The closed session is not fed while the reconnect waits; speech from the whole gap is delivered once after the new setup | **R7/R4** |
| L1.67c | A session error during a replacement window | Held audio is dropped, not delivered stale seconds later; the healthy side is unaffected | **R7** |
| L1.67d | More speech during the window than the queue holds | A rolling ~3.2s window — newest chunks win, staleness stays bounded however slow the reconnect | **R4** |

Audio startup as a transaction (#16, 2026-08-10). The choreography runs
against the `AudioGraphControlling` seam (`AudioStartupTests`), so ordering,
the once-only player wiring and the rollback are pinned without an
AVAudioEngine. Verified by reintroducing the original behaviour (wire every
start, no rollback): four of the five cases fail; the AEC case passes both
ways because it pins behaviour that predates the fix.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.68 | start → stop → start | The player node is attached and connected exactly ONCE per engine lifetime; the tap cycles with every start | **R8** |
| L1.68b | The engine fails to start | Rollback through the shared teardown — no tap, no playback, no activated session left; the next start succeeds | **R8** |
| L1.68c | The 0 Hz placeholder format a cold launch can report | The converter guard's throw unwinds the same way | **R8** |
| L1.68d | AEC cannot be enabled | Logged, not fatal — full-duplex without cancellation beats not running (pre-existing decision, pinned). Since #130 also surfaced and retried: L1.109 | **R6** |
| L1.68e | The 0.5s mic watchdog rebuild | Shared teardown first, then a restart that obeys the once-only wiring | **R8/R4** |

The watchdog's exhausted case (#87, 2026-08-12). Two rebuilds that both came
up dead used to end as a silent no-op — `isRunning` stayed true, the button
read as listening, and speaking did nothing. The third strike now gives up
loudly: the shared teardown, exactly once, and `onMicUnrecoverable` fired;
the view model stops the UI and shows the existing reviewed sentence
(`micResumeFailed` — no new copy, so L1.43/L1.44 are untouched). The first
two attempts and the 0.5s cadence are unchanged. Verified fail-first: with
the silent no-op back, L1.68f fails on every terminal assertion; L1.68g
passes both ways because it pins that the cap must not become a hair
trigger, which was never broken.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.68f | Zero mic buffers through both rebuilds and the next check | Give up LOUDLY: shared teardown exactly once, `onMicUnrecoverable` exactly once, `isRunning` false — no third rebuild, no silent no-op | **R8** |
| L1.68g | A buffer lands after the first rebuild | The later checks are no-ops: no give-up, no further rebuilds, the run stays up | **R8/R4** |
| L1.68h | The view model's give-up handler | The button returns to tap-to-start and the EXISTING reviewed sentence (`micResumeFailed`) shows — the same pairing the failed automatic resume uses | **R8/§4.3** |

Cost accounting (#4, 2026-08-10). Usage frames are recorded in the session
callback ahead of the registry token check — billing happened whether or not
the instance is still current — and nowhere else. Verified fail-first: with
the recording back in `handle()`, both late-frame cases fail.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.69 | A usage frame in flight when the run stops, or from a superseded instance | Counted — a mute or goAway renewal must not lose the frames it had in flight | **costs** |
| L1.69b | A current session's usage frame | Counted exactly ONCE — the recording moved, it did not gain a second site | **costs** |

Late fragments (#39, 2026-08-11). The straggler rule the codes gate has had
since 2026-07-29 now covers the transcripts too: a fragment arriving while
the mic has heard no speech this turn is the previous turn still echoing out
of the server, and it must not rebuild per-turn state. Driven through the
real service — event route, idle and finalize timers — with fake sockets.
The timers are the ones the service arms, fired on a `ManualClock` the test
advances (#153); until then each case slept ~8s of wall clock and lost the
race under load.
Verified fail-first: with the gates removed, the repro case commits a second
bubble whose lines are strict prefixes of the first, the filed shape
verbatim. Known residual, same as the codes gate: a room loud enough to
cross the speech floor continuously makes the gate transparent.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.71 | A committed turn, then transcript fragments (prefixes of both lines) with no mic speech since the reset | Exactly ONE bubble — the stragglers rebuild nothing | **R1/R3** |
| L1.71b | A genuine reply immediately after the commit, mic energy first | Commits normally — the gate is a straggler filter, NOT the cooldown the issue forbids | **R4/R6** |

Log backup exclusion (#92, 2026-08-12). The diagnostic log carries both
speakers' words, and `Documents/` rides iCloud and local backups by default —
the one automatic copy "logs never leave the phone by themselves" (#8) did
not cover. Every log file now carries `isExcludedFromBackup`: the primary
when its handle opens, every kept run after the rotation moves (a move can
shed the attribute), and the concatenated share file when it is produced.
The tests write through the real `DiagnosticLog` into an injected temporary
directory and read the resource value back off disk; the rotation case runs
the real launch-rotation path by opening a second instance over the same
directory. Verified fail-first: all three cases fail without the exclusion
calls.

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.78 | A fresh log file, written through the real type | `isExcludedFromBackup` reads back true on the primary file | **privacy** |
| L1.78b | A second launch over an existing log (the real rotation, a move) | The rotated `.log.1` AND the fresh primary both read back excluded | **privacy** |
| L1.78c | The concatenated share file for the manual share row | Reads back excluded — tmp/ not being backed up is an OS default, not a promise | **privacy** |


Start serialization (#13, 2026-08-10). One pending start attempt at a time,
owned and generation-stamped; the permission prompt is replaced by a
continuation the test resolves by hand, so the interleavings run as
deterministic cases (`PendingStartTests`) through the real `toggleButton()` /
`beginListening()` / `handleScenePhase()` paths. Verified by reintroducing the
original wiring: all three guards removed fails the double-tap case with the
original symptom (two service starts), and each guard alone has a failing test
when removed — the double-tap case stays green with only the `toggleButton`
branch gone, because `beginListening`'s own gate also refuses it (defense in
depth, on purpose).

| ID | Given | Expect | Rule |
|---|---|---|---|
| L1.66 | Two taps during one delayed permission prompt | Exactly ONE service start, and the app still ends up LISTENING — an accidental double-tap must never leave it silently off | **R8** |
| L1.66b | A second `beginListening()` racing a pending one (resume vs. tap) | Refused at the gate — one start owns the session | **R8** |
| L1.66c | Backgrounding while the prompt is up, then the grant arrives | ZERO starts — audio and sockets must not open off screen; no auto-resume for a start that never happened; a fresh tap works | **R8** |
| L1.66d | A stale grant resolving after a NEWER start is already pending | Touches nothing — not the spinner, not the session; the newer start completes alone | **R8** |
| L1.66e | The prompt denied | Launch state cleared, Settings guidance raised — the gate must not change the denied path | **R8** |
| L1.66f | A stop while a start is pending, then the grant | Nothing restarts — a grant from before the stop is void | **R8** |
| L1.66g | An audio interruption begins while the prompt is up, then the grant | ZERO starts — the mic must not open while iOS owns the audio; no resume armed for a session that never ran; a fresh tap works | **R8** |
| L1.66h | Backgrounding lands before the tapped start's first actor turn | The superseded task does NOTHING — no launch state, no permission request, no start — and a fresh tap works (cancellation is cooperative; the scheduling stamp is what kills it) | **R8** |
| L1.66i | Background, or a new interruption, before a scheduled interruption-ended resume runs | The resume is voided through the owned path: no prompt, no start, no stale resume armed | **R8** |
| L1.66j | An undisturbed interruption-ended resume | Still starts, exactly once — the voiding cases cannot pass by the resume path having been dropped | **R8** |
| L1.66k | The interruption ends while the app is backgrounded (call taken, app left mid-call) | The resume is DEFERRED, still armed — zero starts and zero permission work off-screen; `.active` performs exactly the one owed resume | **R8** |
| L1.66l | The grant resolves while the scene is `.inactive` — where the permission alert itself puts the app | Zero audio work; the granted intent is carried to `.active`, which starts on the ordinary alert-dismissal reactivation | **R8** |
| L1.66m | A manual tap after an automatic resume is queued but not yet run | The tap owns the session — the queued task is superseded by the generation bump, and no automatic-resume banner appears | **R8** |

> Beyond the numbered rows: `FillerWordTests` / `FillerWordsFromDeviceTests` /
> `FillerWordFalsePositiveTests` cover hesitation stripping (including the
> seven real words an adversarial review caught the first version deleting),
> and `LiveDirectionMatchesCommitTests` pins that the live line and the
> committed bubble share one direction rule and cannot disagree.
>
> L1.30* live in `SessionRegistryTests` and cover `SessionRegistry`, the rule
> that decides whether an asynchronous continuation still belongs to the
> current run and session instance. Extracted for the same reason `TurnLogic`
> was: the service needs audio hardware and a network, so the rule was
> untestable inside it — and GitHub #20 was a defect in the #3 fix that lived
> exactly there. L1.30d is the one with teeth: reintroducing the naive
> `tokens[lang] == token` comparison fails it on both assertions, because
> `nil == nil` is true after a clear. L1.30 itself documents the semantic the
> service relies on rather than catching a registry defect — it passes against
> the naive version, since the original bug was the ABSENCE of any token.
>
> L1.29* live in `LanguagePairTests`, not `TurnLogicTests`, because the bug
> they pin (GitHub #1) was not in any function — it was in the wiring between
> two `@Published` observers, where a `defer`-released guard let one gesture
> apply the pair twice and race two `installTap` calls. Only driving the real
> observed properties can see it, so these drive `ConversationViewModel`
> itself. Verified by reintroducing the original wiring: both colliding cases
> fail with 2 applies, both non-colliding cases stay green.
>
> L1.31/L1.31b close the half of L1.26's problem its fix could not reach: the
> ratio branch returned early whenever the partner echoed, so settled codes
> could never rescue a short translation — and an echo is the common case for
> foreign speech. Verified by reintroducing the early return: L1.31 fails with
> a nil bubble (the turn swallowed outright), while L1.22/L1.22b/L1.26/L1.26b
> stay green, so the false-start guard was not loosened. GitHub #23.
> L1.33* cover `FinalizePolicy`, which the app AND `Tools/l3replay` now both
> compile. The harness previously had no deferral at all: it committed-or-wiped
> on the spot, so L3 reported swallowed turns the shipping app would have
> recovered by waiting. Measured 2026-08-04 across 19 live `de_after_es`
> replays: 58% of failures were turn-lost or turn-split — the exact shape the
> deferral prevents — against 11% genuine mis-attribution. Any L3 result from
> before this sharing carries that error bar (GitHub #21).
>
> L1.41/L1.41b close what L1.31 missed. #23 was filed against a measured
> `"14 Euro"` — **7 characters** — but the fix kept the uncorroborated 8-char
> floor in the echo branch, so the reported case stayed swallowed; L1.31 passed
> only because its example (`"14 Euro bitte"`) is 13. The echo branch now uses
> `minCorroboratedHomeOutput` (5), bracketed by the two measured points: the
> false start `"Ich"` (3) and the real translation `"14 Euro"` (7).
>
> The no-echo branch keeps accepting any corroborated output, and L1.41b pins
> that asymmetry on purpose. An earlier draft applied the 5-char floor to both
> branches for symmetry; review caught that this newly rejected `"Ja"` (2) and
> `"Nein"` (4) — real German answers — to buy rejection of a no-echo false
> start with **zero observed instances**. A floor is worth having only where
> there is an echo to weigh against. L1.22/L1.22b/L1.26/L1.26b/L1.31/L1.31b all
> stay green, so the false-start guard was not traded away for it.
>
> Both floors are **German-calibrated character counts**, and `home` is not
> always German (L1.29e). Tracked in GitHub #38, not fixed here.
>
> L1.43 exists because the mic glyph's amber tint, its strike-through and the
> animation that draws it were keyed to `statusIsPaused`, which is true before
> the first tap — so the first frame of a fresh install showed a microphone
> struck through in `Palette.muted` directly above "Zum Sprechen antippen".
> `statusShowsMuted` is the property that separates never-started from
> muted-after-use, and the difference between the two is invisible in every
> state except that one, which is why nothing caught it for six review rounds.
>
> **What L1.43/L1.43b do and do not catch, stated because the difference
> matters.** The rule now lives in one pure function, `readsAsMuted`, for the
> same reason `bottomNotice` and `mayResume` do — L1.43b drives all eight
> combinations, including the two an instance cannot be put into without audio
> hardware (mid-launch, listening). Both were verified by breaking the code:
> collapsing `statusShowsMuted` into `statusIsPaused` fails L1.43, and dropping
> the `hasEverStarted` requirement fails L1.43b.
>
> What they still do **not** guard is the three bindings in `ContentView`.
> Those are `private` on a `View`, so no unit test can reach them, and
> re-pointing one back at `statusIsPaused` would reintroduce the bug with L1
> green. The seam narrows the target — one named rule instead of three
> open-coded booleans — but it cannot close that. Closing it needs a UI-test
> target, which the repo does not have and which is a decision about CI spend
> rather than a review checkbox.
>
> **Not covered by L1:** that the transcript honours the system text size.
> `@ScaledMetric` is a property wrapper on a `View`, so no unit test can read
> it; it was verified by capturing the same seeded transcript at `large` and at
> AX-XXXL and comparing the rendered text (see GitHub #43). Stated here rather
> than left implied.
>
> L1.42 covers the recovery `micPermissionDenied` never had: nothing cleared
> it, so getting the app working again depended on iOS terminating it when the
> microphone switch is toggled. `noteMicPermission(granted:)` is split out of
> the scene-phase handler precisely so a test can reach it — the branch was
> unreachable before, which is how it shipped unexercised. The scene-phase read
> itself (`AVAudioApplication.shared.recordPermission` on `.active`) stays
> outside L1: it needs a real permission state a test cannot set.
>
> L1.39-L1.41f are the GitHub #28 bundle. **L1.39** exists because the warning's
> colour was chosen with `warning.hasPrefix("Schlechte")` — the German copy was
> a control channel, so rewording the degraded warning would have silently
> turned it red with nothing failing. Text and severity are one value now.
>
> **L1.41c/L1.41d are the tests the first attempt could not write.** Arming
> `resumeWhenActive` needs `isListening`, and the notification handler was
> private, so the ownership fix rested entirely on a doc comment — for a
> failure mode that is *the microphone opening without the user asking*. The
> decision is now split out of the handler (`noteInterruptionBegan()`,
> `noteInterruptionEnded(options:)`, `noteBecameActive()`), which perform no
> audio work and return whether a resume is owed; the handlers are thin callers.
> `automaticResumeCount` makes "exactly one start" assertable, the same trick
> `languageApplyCount` plays for #1. L1.41c drives the last step through the
> real `toggleButton()` rather than the seam it calls, because asserting only
> on the seam would leave exactly the unreachable branch #28 shipped with.
>
> **The `.shouldResume` hint is recorded, not obeyed** (product decision,
> 2026-08-05). iOS almost always attaches an options value, so gating on it
> meant any interruption it did not mark resumable — an alarm, a timer — left
> Heiko silently muted until he noticed. A stop he does not notice is worse
> than a start he can see. L1.40 still pins the parser exactly, because the
> device log's answer has to be trustworthy; L1.41d pins that it no longer
> gates.
>
> **The notice speaks only for a resume that started.** `showMicNotice()`'s
> one caller in the app sits behind `noteAutomaticResumeFinished(started:)`,
> which L1.41e drives both ways — the rule is a function with a test rather
> than a statement ordering inside an async body, where nothing could have
> caught it. An earlier draft had exactly that ordering and no test failed when
> the call was moved above the `await`.
>
> **Two things are deliberately NOT covered**, and are here rather than left
> implied: the real `AVAudioSession` notification payload is not synthesised, so L1
> starts at the seam the handler calls, one line in; and no test drives a
> genuinely failing `beginListening()` — what is pinned is that a failed
> *outcome* raises no notice, not that a real failure produces that outcome.
> L1.34-L1.38 are the GitHub #26 bundle: five edge cases in the state machine,
> written as tests *before* any fix so they document the intended semantics
> either way. Four found real defects — an enum-order tie-break that settled a
> 2-2 vote arbitrarily and then armed the commit veto; an echo-only turn that
> never stamped `lastTurnEnd`, so the next turn's straggler grace was never
> armed; a rejected `commit` that still left `direction` (and therefore
> `translator`) set for a turn that produced no bubble; and `noteOutputs`
> flipping a turn's side *after* it had committed, while the service was
> flushing held audio for the old translator. **L1.38 found nothing, and that is
> its value:** `staleCodeGrace` (2.5s) being longer than `settleWindow` (1.5s)
> looks like a hole — a tally can settle entirely inside the grace — but the
> grace only ever filtered the *previous turn's* language, and a code for a
> different language is a fast reply that should count. The test pins that so
> the asymmetry is not "fixed" by someone reading the constants alone.
>
> L1.7 and L1.8 are the regression tests for the duplicate-bubble bug:
> two independent timers finalizing the same turn, one before the language
> was known — which produced two bubbles with opposite alignment.
> L1.8b also pins down that a *failed* commit doesn't latch R1.
> L1.15–L1.18 encode live-API behavior discovered by the L3 replays on
> 2026-07-25 (see §L3): straggler code events after a finished turn, garbage
> codes/transcripts from the session whose target equals the spoken
> language, and opening bursts that misdetect unanimously before
> self-correcting. Each was reproduced live before being pinned here.
>
> L1.47–L1.47g are the GitHub #75 bundle, written from an instrumented
> failing replay rather than a hypothesis. Two prior hypotheses died on
> measurement first: a third "referee" session (6/10 vs a 5/10 baseline —
> no tie for it to break; branch `feat/de-es-referee-session` kept) and
> #75's own home-silence-confirmation suspicion (the failing turn resolved
> through the ratio path; the confirmation window was never consulted).
> The per-event timeline (`L3_VERBOSE` now timestamps every IN/OUT chunk)
> showed the real mechanism: the de session mis-hears the German opening
> as Spanish, translates that misreading back into German, then repeats
> the rest verbatim — full-length output, ratio 1.1, every size floor
> passed. The tell is #45's: the output is built from the input's own
> words. Echo-share (fraction of output tokens already present in the
> turn's transcripts) measured over 20 replays / 39 outputs: genuine
> translations 0.00–0.17, echoes 0.80–1.00 — a clean gap, thresholded at
> 0.6 with a 4-token floor so #45's cognate/number/name rows keep
> counting as translations. Two rules share the primitive: a long
> high-share home output is no translation (L1.47/47b), and the
> codes-veto — whose premise is "the partner output is an echo" — yields
> when the settle is the partner language and the partner output proves
> itself a translation (L1.47, the failing run's exact shape: the
> mis-hearing session's votes had settled the codes on "es").
>
> The comparison sets differ on purpose, and the first cut got that
> wrong (L1.47h, from the first post-fix replay): when a session
> mis-hears German toward Spanish, its transcript converges on nearly
> the same Spanish the partner legitimately translates into, so against
> the UNION of transcripts the genuine translation read as an echo and
> the veto swallowed the turn — a wrong-side failure traded for a
> lost-turn one. An echo is damning in ANY session's reading (that same
> run put the home echo in the partner's transcript, not its own), so
> `isRoundTripEcho` keeps the union; a translation proves itself only
> against what the translating session ITSELF heard, so
> `looksTranslated` takes the session's own transcript. The known
> residual: the mirror shape (Spanish misread toward German after
> Spanish context) would poison the union in the other direction —
> zero instances in 30 measured runs, all mishearings ran home-ward
> with the priming, so it stays a documented non-case rather than a
> paid-for guard, per the L1.41b precedent. Verified against the old
> behaviour by neutering both predicates to constant-false: exactly
> L1.47, L1.47b, L1.47g and L1.47h fail, the other 42 pass — so the
> guards the old table pinned were not loosened.

## L2 — Protocol tests (real API, no app)

Standalone tools that talk to the Gemini Live API directly, proving
whether a problem is *ours* or *theirs*: `Tools/l2probe.sh` (one-shot
probe) and `Tools/l2expiry.sh` (session-lifetime probe, ~10–20 min), both
compiled against the app's real `GeminiLiveSession`. `Tools/livetest.py`
is the Python twin and is **not** a working probe — see below.

**Every harness takes `ENGINE=gemini|openai|grok`** (default `gemini`) and
builds its sessions through the app's own `LiveSessionFactory`, so
`ENGINE=openai Tools/l2probe.sh de "Where is the train station?"` and
`ENGINE=grok Tools/l3replay.sh` exercise exactly what the sheet's picker
would run. The key comes from the engine's `Secrets.plist` entry
(`OPENAI_API_KEY`, `XAI_API_KEY`).

**OpenAI, verified 2026-09-23.** L2 translated into de, en and es on the first
try, with the documented wire shapes and no unrecognized frames. L3 went 83/84
on the first run: `en_short` produced no translation, then passed twice on
rerun. That run also showed `fi` and `id` language votes, which the transcript
witness let through because `NLLanguageRecognizer.languageConstraints` does not
constrain (see L1.129). With the witness filtering, the next full run went
**89/89**. One run is a data point, not a flake rate. **Grok has not been run
against the live API** yet: no key.

**Engine comparison, 2026-10-16** (`ENGINE=… Tools/l3replay.sh`, the four engines
with keys, run in parallel on the same 11 recordings). The time is when each
bubble committed, from the start of the clip; L/R is the side.

| Case | Gemini | OpenAI Translate | OpenAI Realtime | Soniox |
|---|---|---|---|---|
| en_short | L 7.1 | L 7.1 | L 5.9 | L 4.7 |
| de_short | R 6.3 | R 5.2 | R 5.8 | R 4.6 |
| es_short | L 6.7 | L 7.0 | L 6.0 | L 6.1 |
| en_entities | L 7.6 | L 7.0 | L 5.7 | L 6.6 |
| en_long | L 24.6 | L 25.1 | L 27.0 | L 28.1 |
| de_after_en | L 6.4, R 13.6 | L 6.0, R 12.9 | L 4.5, R 13.7 | L 4.4, R 12.9 |
| de_after_es | L 6.7, R 19.9 | L 6.0, R 20.1 | L 5.9, R 20.5 | L 5.8, R 21.3 |
| de_pause | R 11.0 | R 12.1 | R 7.9, R 11.9 | R 5.7 (+ a second bubble after the replay ends) |
| de_price_short | L 6.4 | L 6.7 | L 5.2 | L 4.6 |
| **L3** | **89/89** | **89/89** | 86/89 | 87/89 |

- **Sides:** every bubble on every engine landed on the correct side.
- **Speed:** Soniox committed short turns fastest, 1-2s ahead of Gemini, and
  long ones slowest: its voice is generated after the text, so a long
  translation finishes later.
- **Failures:** all of them are `de_pause`. The two engines that close a turn
  at the first sentence's end (OpenAI Realtime, Soniox) give two correct
  bubbles where the case expects one.
- **Cost per hour:** Soniox about $0.35 against $1.20 for Gemini and about $4
  for OpenAI Translate (ARCHITECTURE.md, "Engines").

**`Tools/l2probe.sh <target> "<sentence>"` is the working one-shot probe**:
it rides the Swift `GeminiLiveSession` — the path the app ships. It exists
because `livetest.py` went silent server-side while the Swift path worked
(#76: setupComplete, then nothing; fixture audio, setup-wait, compression
and a websockets 12↔17 bisect all eliminated client-side). livetest.py
stays for protocol experiments, with the caveat that its results are
currently evidence about the Python client, not the API.

Re-measured 2026-08-13, and the picture is unchanged: `l2probe.sh` returned
`Wo ist der Bahnhof?` and `targetprobe.sh de` returned `✓ Hallo, Heiko.` in
the same minutes that nine `livetest.py` variants all returned
`messages: 1` — setupComplete and nothing else, with no error frame. Newly
eliminated that round: the **websockets version** (17.0 was installed
2026-07-30, eleven days before the probe last worked, so the upgrade cannot
be the cause) and **compression** (the server returns no
`sec-websocket-extensions` header at all, so permessage-deflate was never
negotiated and `compression=None` was always a no-op). Also eliminated:
`audioStreamEnd` present/absent, `mimeType` with and without `rate`, 20ms
and 64ms chunking, waiting for setupComplete before streaming, and a Darwin
user-agent. What remains untested is below the application layer — TLS or
HTTP client fingerprint — which is not reachable from this repo. The
practical conclusion stands: probe with `l2probe.sh`.

The one-shot probe **exits nonzero when the API misbehaved** — a server
error, a setup that was never acknowledged, an empty transcript, or no
translated output (#20; it used to print all of that and exit 0, so a
script checking `$?` saw green on a completely failed probe). The pass/fail
predicate is pure and pinned by `Tools/tests/livetest-validation.py`, which
needs no network and runs with the other L0 scripts.

`Tools/numberprobe.sh` measures whether spoken numbers survive translation
(#33), on the wire path the app ships: ten German sentences through `say`
and the real `GeminiLiveSession`, checked for the value coming back. It
accepts any faithful rendering — `185`, "one hundred eighty-five", and
`4:42 PM` for *sechzehn Uhr zweiundvierzig* all count, because the question
is whether the VALUE survived, not how it was spelled. The first version
checked digits only and scored 8/10 by calling a correct 12-hour conversion
and a correctly spelled "nine" failures; a harness that overstates the bug
it measures is worse than none.

**Measured 2026-08-14: 10/10, including `hundertfünfundachtzig` → 185** —
the exact compound that failed on device at build 2.3.46 (#33). So German
compound numerals are composed correctly through this path, and the device
failure is not a flat model inability. What this does **not** establish is
that #33 is gone: `say` output is far cleaner than a real voice through a
phone microphone in a room with other people in it. It bounds the problem
to acoustic conditions or the specific session and direction, rather than
to numeral composition as such — which is where device evidence should now
look.

The probe also **cannot outlive its session** (#65): one hard deadline
covers connect, send and tail (default 4× the audio length + tail + 30s,
floor 60s; `--deadline` overrides), because a runaway generation — 2355
messages and ~28 MB for a 7-word sentence, measured — never goes
message-quiet, so a quiet tail alone can never fire. A deadline-capped run
fails validation by name with the partial tallies as evidence. On `goAway`
the probe now closes on cue the way `GeminiLiveSession` does, instead of
lingering into the server's 1008.

| ID | Check | Status |
|---|---|---|
| L2.1 | Handshake + setup accepted | ✅ verified |
| L2.2 | Transcription returns text | ✅ verified |
| L2.3 | Translated audio returns | ✅ verified |
| L2.4 | 60-word sentence fully transcribed | ✅ verified (56 words, 100%) |
| L2.5 | Session expiry sends `goAway` | ✅ observed (after ~9 min on 2026-07-25) |
| L2.6 | Reconnect after expiry works | ✅ verified (2026-07-25, `Tools/l2expiry.sh`): `goAway` at ~9 min surfaced as `.closed` — the reconnect trigger — and a fresh session translated 0.3s later |

## L3 — Replay tests (real pipeline, recorded audio)

Feed **recorded audio files** through the real pipeline — the app's own
`GeminiLiveSession` (wire protocol) and `TurnLogic` (turn decisions),
compiled straight from the app sources — against the live API, so the whole
translation stack can be tested without a person talking. Only the mic
itself and the finalization timers are emulated (`Tools/l3replay/main.swift`
mirrors the service's rules); audio hardware stays L4.

Run (talks to the real API; costs a few cents for the full suite):

```
Tools/l3replay.sh                    # all cases
Tools/l3replay.sh en_short de_after_es   # specific cases
L3_VERBOSE=1 Tools/l3replay.sh …     # + per-session event timelines
```

Recordings live in `TestAudio/` and are regenerated reproducibly by
`Tools/make_test_audio.sh` (macOS `say`, 16kHz 16-bit mono — the app's mic
format):

**A TTS fixture cannot reproduce #32**, and the two `de_song_lead` files are
the record of establishing that. On device (2026-08-14) a short German
sentence opening with an English song title flipped to the foreign side
twice, committing a German-into-German "translation". Both replays land
home, from a cold turn and after a preceding German one, with a transcript
identical to the device turn — `"We will rock you ist mein Lieblingslied."`

Two things had to be got right before that negative meant anything. The
first version let `say -v Anna` read the English title, and German phonetics
turned it into `"Wie viel Rock you"` — German words, so the opening was
never English and the case passed for the wrong reason. The fixture now
splices the ENGLISH voice for the title onto the German voice for the
remainder, one utterance, no gap, and the transcript matches the device.

So the sentence is not what flips it, and neither is session warmth. The
remaining difference is a human voice. These cases stay as regression
guards — English-leading German must keep landing home, and a fix for #32
must not buy the short case by breaking them.

| File | Contains | Tests |
|---|---|---|
| `en_short.wav` | "Hello Heiko, how are you?" | Basic English→German |
| `de_short.wav` | "Mir geht es gut, danke." | Basic German→English |
| `de_song_lead.wav` | "We will rock you ist mein Lieblingslied." | English-leading German stays home (#32) |
| `de_song_lead_long.wav` | same, extended past the title | The same, when the German outweighs the title (#32) |
| `es_short.wav` | "¿Dónde está la estación de tren?" | Spanish→German |
| `en_long.wav` | 60-word English sentence | **R5** truncation |
| `de_after_en.wav` | German following English | Direction memory |
| `de_after_es.wav` | German following Spanish | Direction memory + the three-session fix |
| `silence.wav` | 5s of silence | No phantom bubbles |
| `noise.wav` | Background noise, no speech | No phantom bubbles |

**Assertions per replay:**
1. Exactly the expected number of bubbles (**R1**)
2. Correct side for each (**R2**)
3. Original text present in full — word-count floor (**R5**)
4. Translation non-empty and produced by the RIGHT session, not the
   fallback (**R3**, §3.1)
5. No session errors, and **no unrecognized server messages** — protocol
   drift FAILS the run with a bounded sample of the frame (#19; it used to
   print a warning and pass, which let the release gate stay green while
   the parser discarded a new server shape). `L3_ALLOW_RAW=1` downgrades it
   back to a warning for investigating a drift — never for a release run —
   and `L3_INJECT_RAW=1` seeds one synthetic frame so the gate's teeth can
   be demonstrated on demand. "Never for a release run" is enforced, not
   asked: `release.sh` refuses to run at all while either variable is set
   to anything, before it tests, bumps, or builds
   (`Tools/tests/release-rejects-l3-overrides.sh` pins the refusal).

**Flakiness** (measured 2026-07-26, five full runs): expect an occasional
single-assertion flake — 56/56, 56/56, 55/56, 55/56, 56/56. This is a
live-API gate: model detection and timing vary run to run. One failed
assertion in an otherwise-green run means *rerun that case* before
treating it as a regression; the same case failing twice in a row is real.

**Re-measured 2026-09-16, and the rerun rule is not enough on its own.** The
release gate for 2.4.83 failed twice in a row on `main` (53/6, then 70/4), with
the failing set moving between runs: `es_short`, `en_entities`, `de_after_en`,
`de_after_es`, `de_pause`, `de_price_short`. Every failure was the same shape —
a session returning no translation, or a truncated one. By the rule above that
is a regression. It was not, and the way to tell was to run **the last commit
that passed** (f800645, 89/89 on 2026-09-14) against the same live API, in
alternating rounds, one run at a time so neither competes for quota:

| Case | `main` (dc89f1c), rounds failing | f800645, rounds failing |
|---|---|---|
| `de_after_es` | 1 of 3 | 1 of 3 |
| `de_pause` | 2 of 3 | 0 of 3 |
| `es_short` | 1 of 3 | 1 of 3 |

The known-good commit failed the same cases the same day, and every case that
failed on `main` also passed on `main` in other runs (`de_price_short` 3 of 3
in isolation, `de_after_en` 6 of 6). No code regression; the release went out
with `--no-l3` on that evidence. Three rounds cannot separate `de_pause`, so
it is the case to watch.

**So when L3 fails twice, compare against the last passing commit before
calling it a regression** — and run the cases as separate arguments: a
case list held in one unquoted variable reaches the runner as a single
argument under zsh, and only the last case runs.

**The de↔es mishearing** (2026-07-28; mechanism instrumented 2026-08-07,
GitHub #75): German after Spanish can be misheard by the de session as
Spanish, round-tripped back into German at full length, and read as a
real translation — the bubble lands LEFT via the home session. The
historical "~2 of 3 runs" figure predates the shared `FinalizePolicy`
(#21) and overstates it; measured baselines since: 5/10 correct
(2026-08-05, referee experiment) and 9/10 (2026-08-07, this fix's
baseline — the live model varies day to day, so single-day rates are
weather, not climate). A third "referee" session was measured and does
NOT help (6/10 vs 5/10 — the codes are not the tie it assumed; branch
`feat/de-es-referee-session` kept for reproducibility). The shipped
mitigation is echo detection (L1.47 bundle): direction accuracy for a
turn-2 side call is scored by `Tools/l3direction.sh`, 10 runs per
invocation, which is also where the before/after numbers for any future
change to this area should come from. Measured for the #75 PR
itself (2026-08-07): de↔es 9/10 → 10/10, with the misheard-echo shape
occurring in 3 of the 10 after-runs and corrected in all 3; the de↔en
control 10/10 → 10/10; the full suite 56/56 after. The intermediate
run that motivated L1.47h came from exactly this loop.

**Known model limitation** (2026-07-25): a *short* German sentence right
after Spanish context is misdetected as Spanish by every session for its
entire duration — transcripts come back half-Spanish ("Me geht es gut").
No client-side logic can fix that (SPEC §6: detection is the model's), so
`de_after_es.wav` uses a longer German reply, which the model detects
correctly after ~1s. The settle-window rule (L1.17) exists precisely so
that transient first second doesn't decide the turn.

## L0 — Tooling tests (no network, no audio, no Xcode)

```bash
Tools/tests/build-number-windows.sh
Tools/tests/shell-syntax.sh
Tools/tests/l1-gate-regenerates.sh
Tools/tests/uitest-accessibility-gate.sh
Tools/tests/release-rejects-l3-overrides.sh
Tools/tests/release-key-preflight.sh
Tools/tests/harness-sources-shared.sh
```

Two L0 suites are **local only**, because they need `swiftc` and the ubuntu
runner has none: `targetprobe-smoke.sh` and `harness-compile.sh`. Putting
them on a macOS runner is the CI spend #14 and #88 both declined. Run them
before a PR that touches the session's dependency graph.

Runs in a couple of seconds and needs nothing installed — it stubs `xcrun`,
`xcodebuild` and `xcodegen`, so it is safe on any machine and in CI. **CI
runs it** (#18): the `l0` job in `.github/workflows/shell.yml`, on ubuntu at
the 1× multiplier, triggered whenever a shell script changes. That became
possible when the scripts' one BSD-ism went away: in-place `sed -i ''` is a
spelling GNU sed rejects, so the CFBundleVersion swap now goes through
`Tools/build_number.sh` — one shared, portable helper (temp file + `mv`,
which also can't leave a backup file where the dirty-tree gates would trip
on it). Verified both ways: the suite passes with GNU sed shadowing the
system sed, and the old spelling demonstrably fails under GNU sed.

`shell-syntax.sh` runs `bash -n` over every tracked `.sh` file (#3):
`deploy.sh` and `release.sh` commit to this repository, and nothing so much
as parsed them before running. It refuses to pass on an empty file list, the
same discipline `l1.sh` applies to its test count. `shellcheck` remains a
separate decision — it needs installing, and putting it in CI is a spend
question.

The build-number suite also pins the app-path resolution (#3): `deploy.sh`
resolves the built app from `xcodebuild -showBuildSettings`, never a glob
over DerivedData — the old `ls | head -1` picked alphabetically, so a stale
hash directory sorting first got *installed* while the fresh build number
was committed. A decoy-directory case fails against the old resolution with
exactly that symptom.

`l1-gate-regenerates.sh` pins the other tooling invariant (#17): **the L1
gate tests the project generated from this checkout.** `Tools/l1.sh` runs
`xcodegen generate` before `xcodebuild test` — the generated project is
gitignored and does not follow a branch switch, so a stale one can silently
omit newly added sources and tests — and a failed generation stops the gate
instead of testing whatever project was lying around. The cases run the
REAL `l1.sh` against logging stubs, so the ordering is asserted on the
script that ships, not a re-implementation. `release.sh` and `deploy.sh`
inherit the guarantee through `l1.sh`, which they both call.

A third case pins the gate's exit status itself: a stubbed `xcodebuild`
prints a passing-looking `Executed … with 0 failures` summary but exits
nonzero, and `l1.sh` must exit nonzero without printing "L1 passed". The
original construct appended `|| true` to the xcodebuild pipeline before
reading `PIPESTATUS[0]`, which zeroed it — a failed build whose output
still carried a passing summary line was reported as a pass.

`uitest-accessibility-gate.sh` pins the same discipline onto the
accessibility gate (#88): `Tools/uitest-accessibility.sh` ended its
xcodebuild pipeline in `|| true` — there so a display `grep` matching no
lines could not fail the run under `pipefail`, but it swallowed the real
status too, on the script whose whole purpose is that the wheels' VoiceOver
claims are verified, not assumed (#14 above). The script now tees the
output aside, reads xcodebuild's status out of `PIPESTATUS`, and asserts a
non-zero `Executed N tests, with 0 failures` count, exactly as `l1.sh`
does. Three cases against stubs, the failing two verified fail-first
against the old construct: a failing xcodebuild cannot pass on its summary
line, a run that executed zero tests is not a pass, and a passing non-zero
run still passes with its summary displayed. The UI-test target itself
stays out of CI — the #14 CI-spend decision stands; only the stubbed L0
cases run there.

`release-rejects-l3-overrides.sh` pins the release side of the L3 drift gate
(#19): a shell with `L3_ALLOW_RAW` or `L3_INJECT_RAW` exported — set to
anything, not just `1` — cannot cut a release. `release.sh` refuses outright
before testing, bumping, or building, and a clean environment sails past the
guard to the test gate. Same idiom as the build-number cases: the REAL
`release.sh` in a throwaway repo, no re-implementation.

`release-key-preflight.sh` pins the Secrets preflight (#89): the archive
ships whatever `HeikoTranslate/Resources/Secrets.plist` contains, and no
other gate can catch a missing file, a blank `GEMINI_API_KEY`, or the
template's `REPLACE-ME` — L1 never exercises the key, L3 takes its own from
`Tools/local.env`, and the build succeeds regardless because the plist is a
bundled resource, not compiled. `Tools/secrets_preflight.sh` (shared, sourced
by both scripts the way `build_number.sh` is) makes `release.sh` and
`deploy.sh` refuse those three states before the test gate and before the
bump, so a refusal moves nothing and there is nothing to restore; a valid key
sails through to the test gate. Structural on purpose — whether the key is
*live* stays L3's and `l2probe.sh`'s job. The suite also asserts what the
preflight must never do: **print the key's value.** Every case's captured
output, refusal and pass alike, is swept for the invented fixture key.
`APP_UPDATE_URL` is pinned as a warning, never a refusal (#9): a release
without it still reaches the test gate, but is told the revoked-key sentence
would tap to nowhere. The extraction goes through `plutil -extract … raw`; on
a machine without a `plutil` (Linux CI) the suite substitutes a stub that
honours the contract the real tool was verified to have — the same contract
`build-number-windows.sh`'s plutil stub answers, since that stub shadows the
host tool for its whole harness.

`harness-sources-shared.sh` and `harness-compile.sh` pin the shared harness
source list (#103). Four scripts compile a `swiftc` binary out of the app's
own files — `l3replay.sh`, `floorprobe.sh`, `l2expiry.sh`, `targetprobe.sh`
— and each used to carry a private copy of that list, so a new file in the
session's graph broke all four and stayed broken in whichever ones nobody
ran. `KeyCheck.swift` (#82) did exactly that: #86 fixed the two being run,
and the other two were found by reading, not by failing (#102). The list now
lives once, in `Tools/session_sources.sh`.

`harness-sources-shared.sh` is the structural half and runs in CI: it
discovers harnesses by what they do (a real `swiftc` command line, not a
mention of one), then asserts each sources the shared list and names no
`HeikoTranslate/` source inline — plus that every file the list names
exists. Verified fail-first: regressed to main's inline shape, both
assertions fire. `harness-compile.sh` is the sufficiency half — it
type-checks all four — and is local only, since `swiftc` is not on the
ubuntu runner. Verified fail-first by deleting `KeyCheck.swift` from the
shared list: all four fail with the original `cannot find 'KeyCheck' in
scope`, which is the signal that was missing in #82.

The invariant under test is the one #16 established and #22 found holes in:
**every build number that ever reaches a screen or Apple exists in exactly one
commit, and no number is ever reverted once it has been seen.** That only
breaks when something fails *midway*, so each case builds a throwaway git repo,
copies the real `deploy.sh` / `release.sh` into it, and makes a specific step
fail:

| Case | Fails at | Expected |
|---|---|---|
| deploy happy path | — | number bumped, installed, committed, tree clean |
| deploy | the build | number restored, nothing committed |
| deploy | the phone never appears | number restored |
| deploy | the post-install `devicectl info` line | number COMMITTED — the phone has it |
| deploy | the build, with a hand edit in `project.yml` | the hand edit survives |
| deploy | the install command itself | number BURNED — the phone may have it |
| deploy | a signal during the build | number restored |
| deploy | a signal after the install | number COMMITTED |
| deploy | a failing pre-commit hook | number still committed, via `--no-verify` |
| deploy | — (dirty worktree) | the uncommitted files are named *in* the commit |
| deploy `--no-bump` | — (staged `project.yml` edit) | not swept into a "Build X" commit |
| deploy `--no-build` | — (after an aborted deploy left a newer artifact) | the artifact's number is reconciled into `project.yml` and COMMITTED |
| deploy `--no-build` | — (artifact older than the repo) | refused, nothing installed |
| deploy `--no-build` | — (artifact, repo and HEAD all agree) | installed, no commit manufactured |
| deploy | — (settings query resolves a stale app) | refused, nothing installed and no number committed |
| release | L1 | nothing moved (the bump hasn't happened yet) |
| release | the archive | number restored, tree clean |
| release | the upload | number BURNED — Apple may hold it |
| release | a signal after the upload | number COMMITTED |
| release happy path | — | uploaded and committed |
| release | the commit, after a successful upload | number KEPT, loud warning, recovery file |
| release `--dry-run` | — | archived, number restored, tree clean |

Run it after touching either script — the scripts commit to the repo, so a bug
in them is a bug in the repo's history.

**Why a failed upload burns its number rather than restoring it.** An exit code
cannot distinguish "never reached Apple" from "Apple took it and something
failed afterwards", and the two mistakes are not symmetric. A burned number
skips one in a counter that is only ever required to *increase* — harmless.
Reverting a number TestFlight already holds is permanent: it will not accept
that number again, so the uploaded build maps to no commit for good. Same
reasoning for a failed install. The commit message says which case it was.

**Four implementation bugs were caught by this suite, none of them visible to
reading:**

1. `set -e` is disabled inside a function invoked as `f || …`, so a failed
   commit fell through and reported success.
2. `git diff --quiet` compares the worktree to the *index*, so a retry after a
   partially-staged failure saw "nothing to commit" and returned success.
3. Bash does not run an `EXIT`-only trap when the script takes `SIGINT` — and
   Ctrl-C during a long `xcodebuild` is the interrupt #22 actually describes.
4. Bash defers a signal until the running child exits, so a trap fired between
   `xcodebuild -exportArchive` returning and the next line: the point-of-no-return
   flag was still unset and the trap reverted a number Apple already had.
   Deterministic, not a rare race — which is why the flags are now set *before*
   their commands rather than after.

## Target devices

| Phone | Screen | Notes |
|---|---|---|
| iPhone 14 Pro | 6.1", Dynamic Island, home indicator | dev/test device |
| **iPhone SE (2nd gen)** | **4.7", home button, NO bottom safe area** | the deployment target in the field; well past the iOS 17 floor |

Layout is driven by safe-area insets, never fixed margins, because these
two differ sharply: a bottom padding that rides the home indicator on the
14 Pro puts text against the glass on the SE. Check both simulators after
any layout change:

```
xcrun simctl create "Heiko SE" com.apple.CoreSimulator.SimDeviceType.iPhone-SE--2nd-generation- com.apple.CoreSimulator.SimRuntime.iOS-26-5
```

## L4 — Device tests (person + phone)

Only after L1–L3 pass. Do these in order and stop at the first failure.

| ID | Do this | Expect | Rule |
|---|---|---|---|
| D1 | Open app, wait for spinner to clear | Ready in a few seconds | R8 |
| D2b | Tap once, speak within half a second | Nothing lost — the mic watchdog rebuilds a dead audio path in ~0.5s | **R4** |
| D2 | Speak English **immediately** at launch | ⚠️ **Known broken** — speech at launch is lost. The app now opens muted with `Zum Sprechen antippen` as a workaround (SPEC §3.2); the underlying bug is still open. Retest by tapping once, then speaking. | **R4** |
| D3 | "Hello Heiko, how are you?" | ONE left black bubble, German audio | R1, R2 |
| D4 | Reply "Mir geht es gut, danke." | ONE right grey bubble, English audio | R1, R2 |
| D5 | The 60-word sentence | Full text, full translation, nothing cut | **R5** |
| D6 | Speak while it's speaking | Your speech is still captured | R6 |
| D15 | Speak a long German sentence with a breath in the middle | ONE bubble, complete; the app does not start talking until you stop | **R5**, §3.3 |
| D7 | 6 exchanges back to back | All work; no failure after round 3 | **R7** |
| D8 | Let it sit **10+ minutes**, then speak | Still works (reconnected silently) | R7 |
| D9 | Mute, speak, unmute, speak | Nothing while muted; works after | R8 |
| D10 | Spanish, then German | German comes back as Spanish | §3.1 |
| D11 | Spanish conversation, mute, unmute, speak German | Still comes back as Spanish (direction memory survives the cycle) | §3.1 |
| D12 | Receive a phone call mid-conversation, hang up | App resumes listening by itself | **R7/R8** |
| D13 | Background the app, reopen it | Resumes listening by itself; nothing streams (or bills) while backgrounded | R8 |
| D14 | Deny mic permission, then tap the button | The Settings instruction appears again on every tap — never a silent dead app | **R8** |

### On-device diagnostic log

The app records every launch to `Documents/heiko-diagnostics.log` in its own
container (previous run kept as `.log.1`, 4 MB cap). The log files are
excluded from iCloud and local device backups (#92) — they move off the
phone only by the owner's hand. No tethering needed
while testing — use the app anywhere, plug in afterwards and run:

```
Tools/pull_logs.sh
```

It lands in `logs/<timestamp>/` (gitignored). Categories: `app` (launch,
foreground/background, interruptions, permission), `audio` (engine start,
input format, per-second mic heartbeat with peak level, converter rebuilds,
mic open/flush), `session` (connect, handshake, setupComplete, errors,
goAway, reconnects, unrecognized frames), `turn` (language codes, direction,
speaker-stopped,each commit accepted or rejected and why), `watchdog` (the 3s
startup health check), `ui` (button taps).

The mic heartbeat is the key line for the launch bug: it distinguishes "the
room was quiet" from "the microphone was dead", which no amount of staring
at the screen can.

### Reporting a failure
Give: which test ID, what appeared on screen (screenshot), what you heard,
and the last words shown before it stopped. That is enough to locate the bug
without guessing.

---

## Current status

| Level | State |
|---|---|
| L1 | ✅ Built and passing — 335 XCTest cases (`Tools/l1.sh`, 2026-09-23, on the engine-picker branch) bound to the real `TurnLogic`, `TurnCoordinator`, `SpeechEndPolicy`, `FinalizePolicy`, `SessionLiveness`, `SessionRegistry`, `AudioWindow`, `AppVersion`, `UIStrings`, `GeminiLiveTranslationService` and `ConversationViewModel`, with the service's timers driven through `ManualClock` (#153) |
| L2 | ✅ Fully verified, including L2.6 reconnect-after-expiry (2026-07-25) |
| L3 | ⚠️ Passing, flaky per case — 89/89 on f800645 (2026-09-14); on 2026-09-16 both that commit and `main` failed one or two cases in about half of the runs, always as a missing or truncated translation, with no code regression behind it (see **Flakiness**). Earlier: 71 assertions across 10 replays (2026-08-10); 56 across 8, twice in a row (2026-07-25). Found and fixed live: straggler-code carryover (wrong-side bubbles), garbage transcripts from the target==spoken session, unanimous-then-corrected opening misdetections |
| L4 | ⚠️ Turn-arbiter branch measured on device 2026-08-18 (build 2.4.75 EC, ~13 min, two sessions): **direction correct on 17 of 17 bubbles** across three pairs — de↔en (3), de↔fr (8) and fr↔en (6). The fr↔en run is the load-bearing one: home was French, and one badly garbled utterance whose partner session reported German (`votes=de×2,fr×3`) still settled home correctly. Speech end held: 19 stops, no commit landed mid-utterance, and the single deferral behaved as designed — a loud mic buffer vetoed the stop, and it sealed 0.25 s later once the mic went quiet. No session errors, no reconnects. **One turn was lost**: a short fragment reached one session, neither session produced a translation, the finalize deferred three times and the turn was then cleared with no bubble and no indication. That is the repair-state gap `docs/TURN_ARBITER_EXPERIMENT.md` names in its own future work, not a coordinator regression — the rejection is the commit gate and the retry ladder is #21's. **Unproven on device:** the #83 resume path (`speaker resumed during the commit window`) did not occur once, so the reconciliation this branch made between #83 and the turn-ID threading rests on L1 alone. Also found, unrelated to this branch: scrolling the language wheel restarted the sessions five times and stopped the microphone five times for one language change (#146). |
| L4 | ⚠️ Partially re-verified on device (2026-08-12): revoked-key recovery passed after four on-device iterations (#9, PR #82); late-fragment filtering (#39), loanword direction (#40) and mic-aware speech end (#36) passed and closed; number transcription measured — shared model-level mis-hearing of German compound numerals, now a decision (#33); code-switching evidence refreshed (#32). Found live: #83, speech resuming in the stopped→commit window is dropped and talked over — the open half of #31. Still owed: the deliberate self-hearing geometry run (#35, case 7), which has fresh incidental evidence (a post-playback fragment recommitted as a small bubble). The ordered plan with per-case log criteria stays on GitHub #71. |

## What I got wrong

Testing at L4 only. Every bug was found by a person talking to a phone,
which is slow, inconsistent, and gives ambiguous evidence. The duplicate
bubble bug is a **pure logic error** that a five-line L1 test would have
caught immediately.

**The fix:** build L1 and L3 first, then never ship to L4 without them
passing.

## Duo prototype

Build 96, Xcode 26.6. The project L1 gate passed 352/352, including the reader projections, stable commit identity, sharing boundary, remounting during one service run, provisional unknown direction, long input and horizontal-hinge proportions. Existing service-level tests exercise interruption, overlap, stale capture callbacks, echo, connection loss, language arbitration and recovery. The accessibility scheme passed 4/4 on the iPhone 17 Pro (iOS 26.5) and 4/4 on the iPhone SE (iOS 18.5), covering settings, all three proposals, portrait/landscape rotation at accessibility XXXL and entry/exit of tabletop with pre-existing owner history. Debug simulator and signed device builds and an unsigned Release configuration compiled. All 14 local shell/Python harnesses passed, including the 154 build-number failure-window checks.

Live L2 used one synthetic English request on Soniox and Gemini. Both returned German. The standalone probe's legacy footer labels an implicit-engine run Gemini, but the factory defaults to Soniox. Explicit Gemini L3 passed 89/89 assertions. Default Soniox L3 passed 87/89; both failures were de_pause (two speaker-stop releases and a seven-word first original). The single-case retry reproduced both. This engine-specific pause failure predates Duo and remains open.

For the short English replay, the harness's speaker-stop release and commit timestamps were 4.1 and 5.2 seconds on Soniox, and 4.7 and 6.6 seconds on Gemini. These yield 1.1 and 1.9 seconds from detected release to commit respectively (one sample per engine, timing rounded to tenths). These are Mac replay observations; setup, physical microphone, visible pixels and acoustic playback need separate measurement. The gallery recording showed both reader regions changing on the same captured source frame for all four scripted commits. It measures a single simulator compositor, not skew between two physical panels.

The ordinary iPhone install and device limitations are recorded in [the Duo notes](docs/duo.md). Instruments Power Profiler timed out attaching to the phone and returned no usable trace. Energy, thermal behavior and live on-device end-to-end latency have no measurement in this run.

### Build 97 · OpenAI Realtime device replay

On the iPhone 14 Pro (iOS 27.2.1), the signed Debug build started its regular interpreter once under the replay launcher. OpenAI returned `expired_secret_key` before session setup completed. Neither utterance entered a connected session. There were zero committed turns. German→English, English→German, and device translation latency remain unverified. The app was subsequently launched normally. The Mac L2 probe and L3 suite also encountered the expired credential (L3 reported 13 assertions passed, 21 failed). Audio-free assertions can pass even when authentication fails.

To repeat, use a current Realtime-enabled `OPENAI_API_KEY` in the local gitignored plist, rebuild and install the Debug Duo target, then run:

```sh
Tools/duo-device-replay.py --device "<paired iPhone>"
```

The runner renders the card-payment question and receipt reply to synthetic WAV files, copies them to the app container and launches the replay on the phone. The iPhone waits for the real service handshake and feeds PCM into the production converter. Its audio session is playback-only and muted. The second fixture waits for the first commit. A matching run ID, one service start, two ordered turns and the payment and receipt concepts in both readers are required for success. Return audio, acoustic echo cancellation and physical display timing require separate verification.

Build 97 passed 352/352 L1 tests and all four accessibility UI tests on each of the iPhone SE (iOS 18.5) and iPhone 17 Pro (iOS 26.5) simulators. Coverage includes the new landing presentation, exclusion of pre-existing owner history, large text, rotation, settings and the return to single-reader mode. The signed Debug device build and unsigned Release build both compiled.

### Build 98 · Physical iPhone Duo debugging

Xcode 27.3 built the signed Debug app with the iOS 27.3 SDK. On a paired iPhone Duo running iOS 27.2.1, the installed app launched with `-DuoDemo`. LLDB attached to the running app, resumed from the initial pause and stopped in `DuoScript.frame(at:)` at `DuoDemo.swift:17`. A second attachment to the same process reproduced the breakpoint. After inspecting the Swift stack and detaching, the same app process was still running.

The test used the fictional caption loop on the inner display. The cover was inactive. The test did not use the camera, microphone or a translation service. It gives no measurement of live translation latency or synchronization between physical panels. The build 97 Realtime authentication failure remains unresolved.

All 352 L1 tests passed on the iPhone 17 Pro simulator with iOS 26.5 under Xcode 27.3. The first launch failed during simulator startup. Explicitly booting the simulator before repeating the test run resolved it.

### Build 99 · Live captions on both physical panels

The signed Debug build ran on an open iPhone Duo with iOS 27.2.1. Launching with `-DuoDeviceDemo -DuoPanelCheck` opened the visible speech magnifier and the fictional conversation. The inner reader advanced while video access was pending. After camera authorization, the cover lit and the partner reader began reporting updates. The tester confirmed the visible camera preview. LLDB found both app scenes in the foreground-active state, with a 669 × 951 point portrait window and a 678 × 466 point landscape window. The debugger detached cleanly.

The optional Debug check writes only the committed fictional turn count from each reader to `Library/Caches/duo-inner` and `Library/Caches/duo-cover`. Both counts advanced through all four turns and wrapped to zero with both backlights on. A single sample can span a turn boundary because the files are read sequentially. Check multiple changes during the current run. The cover's low-level display `active` field stayed false even while its backlight was on and its app scene was active. Window state and changing counts provided independent checks. No camera frames were captured for testing. These observations establish view updates, not optical synchronization or translation latency.

Xcode 27.3 passed 353/353 L1 tests and 4/4 accessibility UI tests on the iPhone 17 Pro simulator running iOS 26.5. The additional test covers reattaching a reader to the running demo and wrapping the script. Neither the microphone nor a translation API was used in the physical demo.

### Build 100 · Two readers without a video preview

The physical iPhone Duo ran the same four fictional turns with the visible light-meter controls. Both backlights stayed on through the sampled sequence and both reader counters advanced through 1, 2, 3 and 4. LLDB found two foreground-active windows measuring 669 × 951 and 678 × 466 points. Across all app windows, zero of the 78 inspected layers were camera preview layers. No screenshot or camera image was collected. The demo left the microphone off.

The first L1 run flagged the changed German menu item. The live entry now uses the same **Beide Displays mit Kamera** label as the demo because the magnifier is gone. After updating the German text inventory, all 354 L1 tests passed. Synthetic exposure tests cover dim, normal and bright conditions, threshold stability and invalid readings. The thresholds still need evaluation in different lighting environments. The test does not measure optical display latency or live interpretation.

On the physical device, a one-shot breakpoint verified the light meter reached the contrast decision after checking for positive inputs and a finite exposure value. The app continued after detach. All four accessibility UI tests passed on the iPhone 17 Pro simulator with iOS 26.5, including rotation and large text.

### Build 101 · Private Realtime setup and two-reader replay

The previously installed OpenAI credential returned HTTP 401 with `expired_secret_key`. The personal Debug build can now validate a replacement before writing to this phone's Keychain. From a paired Mac with Xcode 27.3 selected, run the signed Debug build on an open Duo and start the check with

```sh
Tools/duo-device-replay.py --device "<paired iPhone>" --both-displays --setup-key
```

The key goes into the secure field on the phone. The setup check opens a temporary socket, sends the interpreter configuration and waits for `session.updated` without audio. Only the subsequent replay sends synthetic speech. Omit `--setup-key` to reuse a saved credential. Omit `--both-displays` for the tabletop test. Never pass a credential as an argument or attach a screenshot of the key page.

The physical test requires a handshake, one service start for the conversation, two ordered inputs, the expected payment and receipt meanings in both languages and both counts observed by each SwiftUI reader. `lastInputToCommitMS` measures the time from the final submitted PCM block for each file to the first observed commit, sampled by the 20 ms replay loop. It excludes acoustic input and screen refresh. The reader counts prove view updates only.

The simulator L1 suite passed 358/358, including a separate synthetic Keychain item for save, failed replacement, rotation and removal. Additional tests cover local input checks, error classification and redaction of echoed keys. The unsigned Release build compiled without the Debug setup or replay entry points.

All five UI tests passed on the iPhone 17 Pro simulator with iOS 26.5. The private setup test checks that the field is secure, an empty submission is disabled and neither a partner reader nor camera controls are present while the key is entered.

### Build 102 · Soniox on both physical displays

With the existing local Soniox credential in the signed Debug build, run

```sh
Tools/duo-device-replay.py --device "<paired iPhone>" --engine soniox --both-displays
```

The runner supplies a launch-only engine choice and checks the reported engine. The device rejects a missing or unsupported provider, or OpenAI key setup paired with Soniox, before opening either the test or key entry. The runner defaults to OpenAI Realtime for compatibility.

On an open iPhone Duo, one Soniox service start translated the two synthetic card-payment and receipt fixtures in the expected directions. Both SwiftUI readers reported counts 0, 1 and 2. Both physical backlights were on. The German input took 3,544 ms from its final PCM block to the observed commit. The English reply took 3,576 ms. These are individual samples from one muted replay. The test excluded microphone input, acoustic echo, audible playback and optical refresh timing.

The Soniox L2 receipt probe succeeded. L3 passed 87 of 89 checks. The two failures matched the pre-existing `de_pause` split. The single-case retry again reported two releases and seven words in the first original. L1 passed 360 of 360 checks, including explicit provider selection and isolation of the replay override from stored preferences. The unsigned Release build compiled.

All six simulator UI tests passed, including rejection of OpenAI key setup during a Soniox replay. After the physical test the live view opened with both backlights on and the microphone idle. The device preferences contained Soniox, German and English.

### Build 103 · Live captions on both physical displays

On an unfolded Duo running iOS 27.2.1, the build 102 replay command exercised the automatic cover policy, production readers and live Soniox using synthetic German and English audio. The runner substituted the start gesture and injected PCM on the phone. Both panels were on. One service start yielded two correct turns. Both readers reported 0, 1 and 2 committed messages.

| Measurement in this run | German input | English reply |
| --- | ---: | ---: |
| Draft changes on the inner reader | 16 | 2 |
| Draft changes on the cover | 2 | 10 |
| First translated draft before commit | 5,557 ms | 4,610 ms |
| Final input block to observed commit | 3,417 ms | 3,416 ms |
| Absolute difference between reader commit callbacks, rounded to milliseconds | 0 ms | 0 ms |

A second run passed with the same draft counts, two correct directions, one service start and both backlights on. Its translated drafts preceded commit by 5,578 and 4,617 ms. Final-input-to-commit times were 3,419 and 3,441 ms, with both reader callback differences again rounding to zero.

The lead times measure how much earlier a provisional translation appeared than the final text. They are not onset latency. The callbacks measure SwiftUI updates. Neither physical screen refresh timing nor optical synchronization was measured. The replay excluded live microphone capture, acoustic echo and audible playback. Folding mid-sentence, calls during dual display use, sustained heat and energy consumption still need real-world trials.

All 366 L1 tests passed on the Duo, including native renders at 669 × 951 and 678 × 466 points, accessibility text, turn replacement and sharing policy. The four source checks now read the same public Swift files from the test bundle on hardware. The 14 local script checks and unsigned Release build passed. The Soniox L2 probe succeeded. L3 passed 87/89. The known `de_pause` case again produced two releases and a seven-word first original. One retry reproduced both failures. The Mac simulator service stalled before testing. No other simulator session was restarted. On hardware, the separate XCUITest runner timed out while enabling UI automation before any UI test ran. Rotation via XCUITest, the tap sequence and VoiceOver navigation remain unverified on this build.

After testing, the live interpreter launched with the microphone off. Both physical backlights were on and the saved choices were Soniox, German for the owner and English for the partner. The [demo loop](docs/duo/heiko-duo-loop.mp4) uses only scripted SwiftUI gallery frames and contains no live screen or camera recording.

### Build 104 · Hold to talk

All 374 unit tests passed on an open Duo. The new checks cover release before task entry, a delayed permission grant, rapid presses, inactive/background and interruption transitions, settings, an obsolete idle timer, queued PCM, microphone recovery, handshake buffering, the Soniox final marker and hit testing the visible SwiftUI mic circle. The legacy continuous-mode tests explicitly opt in through the Debug initializer. The app defaults to hold-to-talk and Release always requires it.

The two-display Soniox replay substituted two presses and two releases, one per synthetic fixture. It verified a removed input callback after each release and reported one translation service start, input off at completion, two correct language directions and both readers advancing through 0, 1 and 2 turns. Observed last-input-to-commit intervals were 3,541 and 3,516 ms. Both readers showed translated drafts and both callback differences rounded to 0 ms. No real microphone input or audible playback was used.

The unsigned Release build compiled. Soniox L3 passed 87/89 checks. The existing German pause case again issued two releases with seven words in the first original, also on its single retry. The replay covers the model and service paths with synthetic input. Finger gestures, real microphone hardware shutoff, acoustic playback and VoiceOver direct touch still need hands-on verification.

### Build 105 · Top-aligned inner reader

The Duo ran 375 unit tests with zero failures. The inner reader test checks that the pill starts at the top edge within half a point, centers within one point and retains at least a 44-point touch target. The unsigned Release build compiled. The paired reference images show synthetic reader layouts only. Camera metering remains disclosed in owner settings and the permission prompt.

Soniox L3 passed 80 of 84 evaluated assertions on the initial run. The short English fixture produced no message once and passed 8/8 on its retry. The German pause fixture produced two messages and two releases, with seven words in the first original. The retry passed 7/9 and repeated the two releases and short original.

The signed build reported a top coordinate of 0 points during the two-display Soniox replay. Two synthetic holds and two releases produced two correctly directed turns in one session. Both readers advanced from 0 to 1 to 2 and received drafts for each turn. Input was off after release. The live app reopened with both physical backlights active and its microphone off.
