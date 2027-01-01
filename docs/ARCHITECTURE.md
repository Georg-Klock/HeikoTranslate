# Heiko Translate — Architecture (current)

Technical truth as of 2026-09-23. The product behavior this implements is
`SPEC.md`; how it's tested is `TESTING.md`. The original design writeup with
the full decision history is `docs/history.md` (historical — this file wins
where they disagree).

## The shape of the app

```
 mic audio (16-bit PCM, 16kHz, mono) — full-duplex, AEC keeps our own
    │                                  speaker output out of the mic
    ├──────────────────────────┐
    ▼                          ▼
[home session]         [partner session]      GeminiLiveSession.swift ×2
 target: home           target: partner       (one WebSocket each; the
    │                          │              pair chosen in Settings)
    └──────────────┬───────────┘
                   ▼
        TurnLogic (pure, tested at L1)        Models/TurnLogic.swift
        which language was spoken? → which session's output is the
        real translation? → may this turn become a bubble?
                   ▼
        GeminiLiveTranslationService          orchestration: audio I/O,
        plays the translator session's        timers, reconnects
        audio, commits one bubble per turn
                   ▼
        ConversationViewModel → ContentView   one screen, one button
```

## The language pair (2026-07-28)

Settings select an explicit pair: home (right side, large type, default
German) and partner (left, default English/🇺🇸) from de/en/es/ko, every
code verified against the live model (`Tools/targetprobe.sh`). Both wheels
offer the same four; either language can take either side.

**Exactly two sessions run, and only the pair's two.**
`GeminiLiveTranslationService.start` (reached from
`ConversationViewModel.beginListening`) connects one `GeminiLiveSession` per
side and records the pair in `activePair` (the `for lang in [home, partner]`
loop); every mic chunk is forwarded to both. `Lang.allCases`
is the settings menu, never the session set. Conflating the two is a bug
that has actually shipped: the startup watchdog treated `allCases` as the
thing to keep alive and spun up all six languages of the time, which the
device log caught as a turn carrying output from five sessions on a
two-language pair. Nothing runs a language the user did not select, and
changing the pair mid-conversation tears both sessions down and rebuilds
them (coalesced, so one spin of the wheel is one restart).

The direction doctrine generalizes: the home session translates
substantially iff the input was not the home language; partner-session
output plus 1.2s of home silence means the home language was spoken. The
historical section below explains why three sessions existed before the pair
was explicit.

### Why the language set is small (2026-08-18)

The set is four languages, and that is a routing constraint before it is a
product one. Direction is inferred, never declared: the router reads who
spoke from which fixed-language session produced plausible output, and that
signal is circular. A session pinned to one language will transcribe a
neighbouring language as its own and vote for it confidently, which is what
#125, #121, #137 and #128 each document from device logs. Everything in
`TurnLogic` under "Turn lifecycle" step 4 below (the per-session vote
records, the crossed-evidence rule, echo share, the #32 function-word
discriminator) is error correction over that one unreliable witness, so how
well it works is a property of the pair, not of the code.

Pair difficulty therefore tracks acoustic distance and shared vocabulary,
and the v1 set was chosen so that every pair in the mesh leaves the
crossed-evidence machinery something to work with. French was cut because it
adds fr↔es and en↔fr, both high-cognate and low-distance, which puts the
#125 shape back into an otherwise clean mesh. The full rationale and the
conditions under which this relaxes are `SPEC.md` §3.0; the independent
witness that would relax it is #135.

## Engines: Gemini, OpenAI, Grok (2026-09-23)

The pair's two sessions can ride one of three vendors, chosen on the
settings sheet (SPEC §4.4). **Only the session changes.** Turn arbitration,
audio I/O, reconnects and every R1–R8 guard are the same code on every
engine, because an engine is chosen at exactly one place:
`LiveSessionFactory.make` (`Services/RealtimeDialects.swift`), which the
service calls whenever it builds a session and which the L2/L3 harnesses
call too. All three emit the same `GeminiLiveSession.Event` stream.

| | Gemini | OpenAI | Grok |
|---|---|---|---|
| Model | `gemini-3.5-live-translate-preview` | `gpt-realtime-translate` | `grok-voice-latest` |
| Kind | translate model, fixed target | translate model, fixed target | general voice agent, told to interpret |
| Endpoint | Live `BidiGenerateContent` | `/v1/realtime/translations` | `/v1/realtime` |
| Input audio | 16kHz | **24kHz only** (`PCMResampler16to24`) | 16kHz |
| Detected language | streamed by the server | **none** — read off the transcript | **none** — read off the transcript |
| Turns | continuous | continuous | server VAD; output starts after the pause |
| Session end | `goAway` | `session.closed` | socket close |
| Session code | `GeminiLiveSession` | `RealtimeSocketSession` + `OpenAITranslateDialect` | `RealtimeSocketSession` + `GrokVoiceDialect` |

OpenAI's translation model has the same shape as Gemini's (one output language
per session, source auto-detected), so the two-session design carries over
as-is. Grok is a conversational model, which brings two extra measures:
its instructions forbid answering what it hears, and the dialect deletes each
turn's conversation items once the response is done, so that no history builds
up for the model to start taking part in.

**The language witness.** `TurnLogic` decides direction from per-session
language codes, and neither OpenAI nor Grok sends any.
`TranscriptLanguageWitness` supplies them from the input transcript, using
Apple's `NLLanguageRecognizer` limited to the app's four languages. It abstains
below 12 characters and forgets after a 1s gap. Both sessions of a pair
therefore vote from their own transcripts, and the crossed-code machinery sees
agreement far more often than on Gemini. Whether that makes direction more
reliable, or only differently wrong, is a device question: this witness reads
the vendor's own transcript, so it is not the independent witness #135 asks
for.

**Heartbeat.** Gemini streams usage frames continuously, and the connection
banner treats their absence as a starved uplink. The other two engines are
quiet between utterances, so `RealtimeSocketSession` pings every 2s and
reports each pong as `.heartbeat`. The event feeds the banner's liveness clock
but not the mute watch (#139), which still judges a session only by what it
transcribes.

**Silence gate (OpenAI and Grok).** OpenAI bills per minute of audio received,
per session, silence included, and the app listens from launch (R4). Live mic
chunks on those engines pass through `AudioGate`:
- While the room is quiet, the last 1s of audio stays on the phone and nothing
  is sent.
- The gate opens when a chunk's RMS passes 250, below the 400 speech floor on
  purpose. It sends that second of pre-roll first, so a word's soft onset is
  not lost.
- It stays open for 4s after the last loud chunk, because the model needs
  trailing silence to finish the sentence.

Each run logs `audio gate: sent Xs of Ys heard`. L3 on OpenAI passes 89/89
through the gate (2026-09-23). Replaying the gate over a scripted, dense
device conversation sends about 76% of the audio, so it saves little while
people talk and nearly everything while nobody does. Gemini is not gated:
input is the cheap half of its bill, and its behaviour was measured on a
continuous stream.

**One-session interpreter (`openAIRealtime`, 2026-09-23).** A single
`gpt-realtime-2` session told to interpret both ways, instead of one
fixed-target session per side (`Services/InterpreterHub.swift`):
- Each of the two sessions the service builds is a proxy onto one shared
  connection. Only one proxy's copy of each mic chunk is sent.
- A reply is held until its transcript shows which of the pair it is in, then
  delivered to that language's side, with the other language cast as the
  speaker's vote on both sides. The translating side talks and the other
  stays silent, which is the shape `TurnLogic` already reads.

Measured before building it: the API refuses audio and text output together,
and with audio only, a language label asked of the model is spoken aloud. So
the language is read from the reply, not asked for.

This engine is turn-based: it translates only after the speaker pauses.
- L3 went 86/89. The failures were all `de_pause`: two sentences with a breath
  between them became two correct bubbles instead of one, because the input
  transcript arrives per sentence, after it ends, so the turn logic commits
  the first before the second's words exist.
- A 58-word sentence committed about 10s after the speaker finished.
- `semantic_vad` (low eagerness) lost two whole English turns and was
  reverted.

Cost: $0.019/min in and $0.077/min out, for one session instead of two.

**Soniox (`soniox`, 2026-09-23).** A different shape again, on the same hub:
one Soniox speech-to-text stream in `two_way` translation mode transcribes
and translates both directions, and a second connection speaks the
translations with Soniox's own voice (`Services/SonioxBackend.swift`).

- **Direction is labelled, not inferred.** Every final token is tagged
  `original` or `translation`, with its `language`. The original tokens'
  language is the speaker's vote. Translation tokens and their voice audio go
  straight to their language's side, skipping the hub's classification.
- **Only final tokens are passed on.** Soniox revises non-final tokens, and
  the service appends every transcript it receives.
- **One voice stream per utterance and language.** The stream is opened by
  the first translated text and closed at Soniox's `<end>` token. A failed
  voice stream is logged and does not end the session; the text still arrived.
- **Keepalives.** Both connections get a keepalive every 10s, because the
  silence gate can leave them without audio for minutes.
- **Cost.** About $0.12/hour of audio for speech-to-text plus translation, and
  about $0.70 per hour of generated voice (2026-09): roughly a tenth of OpenAI.
- **Verified live 2026-09-23.** L2 was correct on the first try. L3 went 87/89,
  every bubble on the correct side, Spanish and Korean included. The two
  failures are `de_pause`: like OpenAI Realtime, Soniox closes a sentence as
  soon as it ends, so two sentences with a breath between them become two
  correct bubbles.
- **Two fixes from those runs.** Codes now come from draft tokens as well as
  finals: finals alone gave a sentence one code. `TurnLogic.staleCodeGrace` is
  also off for this engine (`codesStraggle`): it dropped the fresh codes of a
  speaker who went on to a second sentence, and the turn had no language.

**Server `error` frames** are fatal only before the session is ready. After
that they are logged and the session continues, because these protocols report
a rejected client event (for example a history delete) that way without closing
anything.

**Switching.** A choice on the sheet is persisted immediately and reaches the
sessions once, when the sheet closes, through the same restart path as a pair
change (#146). The service reads `engine` only when it builds a session, and
the view model changes it only across a stop/start, so a reconnect can never
pair two engines.

**Not engine-agnostic yet:**
- The key probe (#9) asks Google about the Gemini key, so it is skipped on the
  other engines. A dead OpenAI or xAI key shows as a connection error, never
  as the update sentence.
- The sheet's minutes-spoken row counts Gemini usage frames and does not move
  on the other engines.
- The microphone-permission text and the privacy policy name only Google.
  Both have to name the new vendors before a build that can reach them goes to
  anyone but the developer.

## Why three concurrent sessions (historical)

Gemini Live Translate supports exactly **one fixed target language per
session** (source auto-detected). German's own target is not recoverable
from audio — it's whichever language the current listener speaks — so the
app follows the conversation (SPEC §3.1): German translates into the last
non-German language heard.

That rule is why all **three** sessions must always run: if only de+en were
open, the first Spanish utterance could be translated *to* German, but
German's reply could never become Spanish — the es session wouldn't exist.
(This exact bug shipped briefly: the code ran two sessions with the partner
hardcoded to English. L1 tests couldn't see it; replaying Spanish audio at
L3 does.)

Normally exactly one session translates any given utterance (the one whose
target isn't the spoken language, per TurnLogic); the sessions whose target
*is* the spoken language stay effectively silent for that turn, and only the
translator session's audio is played.

## Turn lifecycle

1. Mic chunks (16kHz PCM; the chunk is whatever the tap delivers — device
   logs of 2026-08-18 count ~11 a second, and since #131 the first buffer's
   frames and rate are logged once per audio path — every run, every rebuilt
   tap, every converter rebuild (#158) — and both audio windows are sized
   in seconds from them; a device run of 2026-09-16 measured 1600 frames at
   16kHz, 100ms) stream to both sessions of the pair. Audio captured
   before the sockets finish connecting is buffered (up to 16s,
   `pendingAudioWindow`) and flushed on connect (SPEC R4). The mic "opens"
   when every session that is still alive has finished its handshake
   (`openMicIfReady`; a session that errored out does not count against
   it). If one is still missing at the 3s startup watchdog, the laggard is
   reconnected and the mic opens with **partial** readiness rather than
   holding the app in "Verbinde…".
2. Sessions stream back `inputTranscription` (detected language code +
   text — drives the live provisional line and the button glow) and
   `outputTranscription` + audio chunks (the translation).
3. `TurnLogic.noteInputLanguage(_:from:)` locks the spoken language — and
   with it the translator session — by **settling, never first-code-wins**:
   votes are collected for a 1.5s window after the first recognized code,
   then the plurality wins. Live replays showed a turn's opening burst can be
   unanimously wrong (German after Spanish reads as "es" for ~1s before
   every session corrects itself), stragglers keep re-announcing a finished
   turn's language for ~2s after it finalizes (a 2.5s grace window,
   `staleCodeGrace`, drops exactly those — a different language right after
   a turn is a fast reply and counts), a stale vote tally expires after 4s
   so a stray code can't pre-expire the settle window, and the session whose target equals the
   spoken language can emit pure garbage ("ja" + a katakana transcript for
   plain English — those codes cast no global vote).
4. **Which session reported a code is itself evidence** (#83/#84,
   2026-08-10). Alongside the global tally, `TurnLogic` keeps a per-session
   record of that session's own votes — keyed by the raw code, so unmapped
   ones like "ja"/"pt" compete rather than vanish. This exists because the
   earlier tell, token overlap between an output and what was heard, was
   deciding who spoke on the strength of plurals and apostrophes. Measured
   across 50 kept replay logs: every mis-hearing round-trip turn shows the
   **crossed** pattern — the home session votes the partner language
   unanimously while the partner session, which heard the German correctly,
   votes home — and no genuinely-foreign turn ever has the partner session
   reading home. So a high-overlap home output counts as an echo only when
   the partner's own reading corroborates that home speech happened, and the
   foreign-language veto yields only for that complete crossed shape:
   partner settle **plus** partner-home evidence that predates the settle
   **plus** a corroborated round-trip echo. The corroboration bar is a
   strict plurality within that session's own votes and a quorum of three —
   two strays were reproduced committing an English echo as Heiko's own
   bubble. Per-session evidence expires with the global tally, settled or
   not; a dead context must not lift a live veto.

   Echo share is not the only overlap signal. **#32's function-word
   discriminator** (`TurnLogic.sharesHomeFunctionWords`, 2026-08-14) asks
   *which* tokens the home output shares with what was heard, not how many.
   A German sentence carrying an English song title comes back
   half-translated — the title rendered into German, the German left alone —
   and scores 0.429 echo share, exactly what a genuine translation full of
   surviving names ("Apple and Google are both in California.") scores. No
   cut-off separates the two; a 0.3 threshold was tried and reverted the
   same hour. What does separate them: the half-translation reuses at least
   two unambiguous home-language function words (*ist*, *mein*), a genuine
   translation of foreign speech reuses none (0 against 2 over the labelled
   corpus). Like the echo test, it counts only when the partner session
   heard home (`partnerHomeEvidence`), and it makes `homeIsRealTranslation`
   return false — not evidence that the speech was foreign. The word list is
   German only; for other home languages the set is empty and the rule is
   inert. `echoShareThreshold` stays 0.6.

   The same corroboration runs in the other direction: when the codes settle
   on **home** and the FULL crossed shape is present — each session reporting
   the other's language by its own plurality and quorum — the home session's
   output no longer gets to overrule them. Device evidence (build 2.3.48,
   2026-08-10) had exactly that state — codes settled `de`, partner session
   voting home nine times, home session mis-hearing nine times — and the
   direction still flipped six times in four seconds, because
   `homeIsRealTranslation` is consulted first and an echo shorter than
   `echoMinTokens` cannot be recognised as an echo, so the size ratio decided
   each streamed chunk.

   The crossed shape is required rather than just "settled home + partner
   agrees", because **those two are not independent**: `spokenLang` is derived
   from a pooled tally that already contains the partner session's votes, so a
   partner session emitting a quorum of stray home codes satisfies both halves
   with the same three votes. That version committed an ordinary foreign turn
   as Heiko's own bubble (L1.64e). The home session's own reading is what
   partner noise cannot forge. And this is deliberately *not* "a home settle
   wins": L1.20 is a measured turn where the codes lie about home and the home
   session's substantial translation is right to beat them — there the home
   session reads HOME, so the crossed shape never forms.

   Three more readings of the same per-session evidence, each from a device
   turn the pooled tally got wrong (2026-09-08; #150, #137, #125):

   - **Concordant home** — the pool settled home AND each session's own votes
     say home AND the partner's output is a translation rather than an echo
     of its own transcript (both sessions can hallucinate one language
     together — #125 measured it — so codes alone are not two witnesses).
     L1.20 has one witness for home; this has two plus the content, and the
     home session's output no longer outranks them. Measured: a home-language turn
     whose home session emitted a near-echo at 0.571 against the 0.6 echo
     threshold, read as a real translation on its size ratio and committed
     to the foreign side with the correct translation discarded.
   - **A settle on neither side** — the pool named a language nobody in the
     pair speaks (`ko` on de↔en, clean German). That is proof the pool is
     corrupt, not evidence about the speech; when the partner session's own
     votes say home, its output is a translation rather than an echo, and its
     own transcript reads as home-language text (two home function words), its
     reading routes the turn instead of the veto dropping it. The transcript
     test is #159: a genuine translation of foreign speech is not an echo
     either, so codes and "not an echo" alone let one lying code stream put
     Spanish on the home side. With any of the three missing — or for a home
     with no measured function-word list — the veto stands.
   - **The two sessions named each other's languages** — the crossed shape. It
     is the same shape whether the home session misheard home speech (#75/#125)
     or the partner session mislabelled foreign speech (#177), so the codes and
     their disagreement cannot separate them; where the home language appears
     can. Foreign speech leaves no home text in either transcript while the home
     session's output IS home text and is not the round-trip echo — the shape of
     a genuine translation. That witness lifts the #125 abstention and the
     crossed shape's claim over the foreign branch, in the live line and at
     commit together. Measured 2026-09-17: three consecutive English turns
     refused on de↔en with the correct German translation produced each time.
     The witness needs enough words for the echo test to answer and the partner
     session's own echo as corroboration, so a partial stream cannot fire it
     (L1.64's oscillation). Both sessions mis-hearing home speech into foreign
     words satisfies every text test and is the documented limit (#179): the
     bubble is built from the mis-transcription either way, and only an
     independent witness (#135) can tell the two apart. Inert for a home with no
     measured function-word list (#176).
   - **The partner echoed** — the partner session's output repeats what that
     session itself heard while the home session's votes say it heard the
     partner language. That is foreign speech echoed back, and the home
     branch no longer commits it as a translation (three English turns
     landed on the home side with themselves as the "translation"). Judged
     against the partner's own transcript, not the union: in the crossed
     shape the home session's transcript is a misreading in the partner
     language that a genuine translation overlaps.
5. Pre-commit a direction is **provisional and re-derivable**. Streaming can
   set `.foreignSpoken` from an echo prefix that arrives before the votes
   exposing it, so a direction whose evidence no longer holds is cleared
   rather than latched — in both directions, since a `homeSpoken` resolved
   before the codes arrive must also clear when a late foreign settle arms
   the veto. Only the translator session's audio plays (energy-gated by RMS
   to skip near-silence), and it is released **only through
   `TurnLogic.committedTranslator`** — a pure gate that names a session only
   after a successful commit. Playing PCM is irreversible and can speak the
   other person's words in Heiko's voice, so a guess is never enough;
   translated audio arriving earlier is buffered so the head of a
   translation isn't clipped.
6. **When the speaker has stopped is decided by `SpeechEndPolicy`**, pure for
   the same reason `FinalizePolicy` is (#21): L1 and the L3 harness run the
   rule the app runs. The transcript-idle timer proposes at 1.2s; the
   microphone disposes. A speech-level mic buffer within 0.5s of the attempt
   means the speaker is plausibly still going, so the release defers and
   re-checks every 0.25s — device evidence had the idle timer firing 148ms
   after a loud buffer, mid-sentence. Accumulated deferral is capped at 2.5s
   so a loud room degrades to the old behaviour instead of holding a turn
   open: the RMS floor was calibrated speech-vs-silence, not speech-vs-babble,
   and the cap is what makes that ignorance safe. A normally-ending turn is
   unaffected — the mic is already quiet when the timer fires. `TurnCoordinator`
   owns the resulting endpoint confirmation and the local turn ID: every
   input-idle, output-tail and deferred-finalize callback must present that ID
   and may finalize only after the microphone has confirmed the endpoint.
7. A turn finalizes when translated audio has been quiet for 0.45s
   (`outputTailTimeout`) — but never while input transcription is still
   progressing, since a pause in the translation mid-sentence is a breath,
   not the end of the turn (truncating there was the long-sentence R5
   failure) — or, if no translation audio ever arrived, when input
   transcription has been idle for 1.6s (`inputIdleTimeout`), a watchdog
   that stops a stale translator swallowing the next utterance. Either timer
   only asks: `TurnCoordinator.finalization` grants the request once the
   mic has confirmed the endpoint, input has been quiet for 0.45s and output
   for 0.65s (`outputQuietPause`); otherwise the timer re-arms. The
   server's `turnComplete` is parsed but ignored: this preview model
   doesn't send it reliably (see wire findings below), so the idle timers are
   the only *proposals* to finalize. `TurnCoordinator` still rejects them if
   the speaker is active or the callback belongs to a completed turn.
   Every timer in this list, and every clock read the service makes, goes
   through one seam — `TimerScheduling` (`WallClock` in the app, `ManualClock`
   in L1) — so the pure rules above receive the same `now:` the timers were
   armed against, and a test advances a virtual clock past the real timer
   chain instead of sleeping on the wall clock and racing it (#153).
8. `TurnLogic.commit` enforces SPEC §5.1's gates and produces exactly one
   bubble per utterance. In order: not already committed (R1); an
   **abstention** when both sessions transcribed the turn and the full
   crossed shape stands on a partner settle, unless the #75 round-trip rescue
   applies (#125/#152 — the evidence contradicts itself, so no side is
   picked); the foreign branch when the home session really translated (step
   4's rules, shared with `noteOutputs`); the **codes-veto** when the settle
   is on a non-home language and neither the crossed-evidence rescue nor the
   third-language overrule applies; a partner translation present and not an
   echo of foreign speech (#137); and a non-empty original and translation on
   whichever side commits. There is **no plurality fallback**: `commit` reads
   only the settled `spokenLang`, so a short turn whose codes never settled
   has no veto and is judged on the sessions' outputs alone.
   `pluralityVote()` settles votes inside `noteInputLanguage` and, at
   `endTurn`, names the finished turn's language for the straggler grace. The
   committed original prefers the **translator session's transcript** (its
   target never equals the spoken language, so it avoids the
   garbage-transcript quirk). The commit also logs what *both* sessions
   heard, escaped onto one line — diagnostic only, and deliberately not the
   transcript-selection input, so a log can distinguish a selection failure
   from a shared mis-transcription. Then `endTurn` resets every piece of
   per-turn state — direction, settle, both vote tallies, the commit latch.
   What survives is the pair itself (`home`, `partner`) and the straggler
   memory: `lastTurnEnd` and `previousSpokenLang`, which arm the grace window
   of step 3. There is no direction memory; with an explicit pair there is
   nothing to remember.

## Audio: full-duplex with real echo cancellation

`.playAndRecord` + `.voiceChat` + `setVoiceProcessingEnabled(true)` on the
input node engages the hardware voice-processing I/O unit — real acoustic
echo cancellation. The mic keeps streaming while a translation plays (so
speech during playback isn't lost, SPEC R6 the honest way) and the AEC stops
the app re-hearing its own output. `.voiceChat` mode alone does **not**
enable AEC for an `AVAudioEngine`; the explicit call matters. Playback is
24kHz PCM through an `AVAudioPlayerNode`.

## Wire protocol — verified against the live API, not just docs

Findings from direct protocol testing (2026-07-19, `Tools/livetest.py`) and
the L3 replay harness (2026-07-25, `Tools/l3replay.sh` — real audio through
the real session and turn logic), all reflected in the code:

- Each session re-announces the detected input language roughly once per
  second, keeps doing so for ~2s **after** an utterance completes, and the
  first ~1s of a new utterance can misdetect — even unanimously across both
  sessions. Hence the settle window, straggler grace, and plurality
  rules in `TurnLogic` (tested at L1.15, L1.17 and L1.19).
- A *short* German sentence immediately after Spanish context can stay
  misdetected as Spanish for its whole duration, transcripts included. No
  client logic can recover that (SPEC §6 accepts it); longer German speech
  self-corrects after ~1s.

- `inputAudioTranscription`/`outputAudioTranscription` must be **siblings of
  `generationConfig`** inside `setup` — the server rejects the nested form.
- This preview model does **not reliably send `turnComplete`** — 60+
  messages for a correctly transcribed and translated sentence, no
  `turnComplete` anywhere. Hence the idle-timeout turn resolution.
- Sessions have a bounded duration and send `goAway`; the client must close
  promptly or get force-closed with a 1008. The service closes its side and
  reconnects (SPEC R7); transport errors after a close are expected noise
  and stay out of the UI.
- Any server message shape the code doesn't recognize surfaces via
  `.raw(...)` into the console log rather than being silently dropped —
  check there first if audio stops coming back.

## Cost

Google's published pricing for the dedicated Live Translate model is about
$0.0053/min audio-in and $0.0315/min audio-out. Both sessions of the pair
stream input concurrently for every open-mic minute (≈2× input cost,
≈$0.011/min), and a typical utterance is translated by one of them. Still a
small fraction of a dollar per conversation — but the app streams
continuously while the mic is open and has **no offline mode**.

On OpenAI, `gpt-realtime-translate` is priced by audio duration: $0.034 per
minute per session (2026-09), so about $0.07 per open-mic minute for the
pair, several times Gemini's cost. Grok's voice pricing has not been checked
here; take it from xAI's pricing page before running it for long.

## Failure handling

- **Audio startup is a transaction, and the player is wired once.** A
  failure partway through `startAudioIO` (engine start, converter creation)
  unwinds through the same teardown a normal stop uses, so no tap, running
  engine or activated audio session survives a failed attempt — the next
  try starts from zero. The player node is attached and connected exactly
  once per engine lifetime; every start used to repeat the pair, which
  nothing documents as safe, on every mute/unmute and watchdog rebuild.
  The hardware touchpoints sit behind `AudioGraphControlling` so all of
  this is pinned at L1 (GitHub #16).
- **The microphone can come up dead on the first start of a process.**
  Measured on device 2026-07-27, when three sessions still ran: all of them
  reached
  `setupComplete` in 4.3s while the input tap delivered *zero* buffers —
  enabling voice processing reconfigures the input hardware out from under
  the freshly installed tap. Rebuilding the audio path fixes it instantly,
  which is what the manual mute/unmute ritual was really doing. A watchdog
  now checks at 0.5s and rebuilds automatically (twice at most). If both
  rebuilds come up dead — never observed on device; every logged occurrence
  was fixed by the first — the next check gives up loudly instead of
  no-opping forever: the run is torn down through the one shared teardown
  and `onMicUnrecoverable` tells the UI to show the stopped state with the
  existing "Mikrofon ist aus — bitte antippen." sentence, so a tap starts a
  fresh run with a fresh watchdog (R8, GitHub #87).
- **A buffer is evidence only for the tap that delivered it.** The tap
  block runs on the render thread and hands each buffer to the main actor
  in unstructured tasks, so a buffer delivered just before a stop or a
  rebuild can arrive after the next tap is live. Each installed tap
  captures a generation by value (the render thread reads nothing of the
  service's state, GitHub #2), every install and teardown moves the
  current generation on, and the main-actor hops drop a buffer from a
  superseded tap before it can count toward the startup watchdog, move
  `MicLiveness`, size the audio windows or be held and sent as speech.
  Without it one queued buffer from a stopped run told the new run's
  watchdog a dead tap was alive (GitHub #160). The session registry's
  tokens (GitHub #20) are the same idea for WebSocket callbacks, kept
  separate.
- **A turn must not end while its translation is still streaming.** Same
  session: `"…wir haben im Moment keine"` committed as one bubble and the
  rest of that sentence, `"Gurken mehr."`, landed in the next one against
  unrelated English. Finalizing now requires the *output* side to have been
  quiet for 0.65s as well as the input side.
- **Held translation audio must survive a late direction.** Measured
  2026-07-29 (degraded LTE): the partner session's whole translation
  arrived in one burst shorter than the 1.2s home-silence confirm, so no
  event ever re-evaluated the direction — the audio sat in
  `pendingOutput` until the post-commit reset silently dropped it, and
  the first translation was never heard. The fix, hardened by an
  adversarial review of its first draft:
  - `speakerStopped` re-evaluates `noteOutputs` (the confirm is
    time-based), and a 0.25s recheck clock keeps re-evaluating while
    audio waits on an unknown direction.
  - A successful commit plays whatever is still held before the reset.
  - Loud audio chunks update `lastOutputAt` (they used not to), so the
    finalize gate's "output quiet ≥0.65s" can't fire mid-stream of the
    translation's audio.
  - After a commit the translator's chunks keep playing straight through
    for a 2.5s linger window (text can commit seconds before its audio
    on a starved uplink) instead of being misfiled into the next turn's
    buffers; new speech cancels the linger.
  - Safety: `noteOutputs` applies the same codes-veto as commit before
    resolving homeSpoken, because the partner session *echoes* foreign
    speech (measured: en session echoed English input while de stayed
    silent) and that echo must never play as a translation. Trade-off,
    accepted: if codes ever mis-settle on a foreign language while the
    home language was really spoken, the audio is now withheld along
    with the bubble (pre-veto the audio played while the bubble was
    rejected — audible and visible behavior now agree). Residual known
    gap: with codes never settling at all, an echo can still resolve
    homeSpoken after 1.2s of home silence — pre-existing, needs
    foreign speech + a silent home session + unsettled codes at once.
- **A settled language can be poisoned — two guards.** Measured
  2026-07-29 15:03 (device): straggler codes from the previous English
  turn kept arriving through 8s of pure silence (mic peaks 0–5) and
  settled the NEXT turn's language as "en" before its speech began; the
  German that followed sent twelve unanimous "de" codes, but a settle
  was immutable, so the codes-veto swallowed the turn — audio and
  bubble. Worse, it was a cascade: the straggler-grace filter was aimed
  at the wrong language because the previous turn's settle had itself
  been poisoned. Guards: (1) the service drops codes until the mic has
  actually heard speech this turn (silence-era codes are stragglers by
  construction; floor 400 RMS vs 991–5263 measured speech); (2)
  `TurnLogic` re-settles after three CONSECUTIVE votes for one other
  language — the normal lying-code noise alternates (en,de,en,de) and
  never reaches three in a row (L1.25/L1.25b).
- **Short answers are real translations.** Measured 2026-07-29 15:27: a
  spoken number's home translation ("14 Euro", 7 chars) fell under the
  8-char false-start floor and the turn was swallowed. The floor now
  applies only while the codes don't corroborate: once they settle on a
  non-home language, foreign speech is confirmed and any nonempty home
  output counts (L1.26/L1.26b keep the "Ich" false-start guard intact).

- **Session errors retry with backoff** (2s/5s/10s, attempts reset on a
  successful setup). Only a persistently failing session stays dead, with
  its error on screen. The mic-open gate counts only live sessions, so one
  failed handshake can't hold the app in "Verbinde…" forever; when both
  sessions of the pair are dead with retries exhausted, the run stops and
  says so instead of spinning (R8, GitHub #4).
- **An abrupt drop after a completed handshake reconnects without a cap**
  (1s/2s/5s, then every 10s). A socket that connected and then dropped
  means an intermittent network, not a bad key, so it keeps trying. Every
  reconnect timer carries a `SessionRegistry` token, so one armed before a
  mute cannot replace the session that succeeded it (GitHub #3, #20).
- **A session that goes mute is reconnected.** Measured on device
  2026-08-17: the home session completed its handshake and then produced
  nothing for the whole run while its partner kept talking, and 20 of 21
  turns were vetoed. The startup watchdog only checks readiness and the
  server-silence check watches any session, so nothing noticed.
  `SessionLiveness.muteSessions`, checked once a second on the mic
  heartbeat, names a ready session that has produced nothing for 15s while
  another session produced content within the last 10s; the service
  reconnects it, at most twice per language (the count is kept for the
  service's lifetime, not reset per run).
- **Session expiry** (`goAway`, observed ~9 min) surfaces as `.closed` and
  reconnects silently (SPEC R7) — verified live by `Tools/l2expiry.sh`.
- **A replacement session hears nothing until its own `setupComplete`.**
  The connect path always guarded against premature audio; the renewal path
  did not — the sending loops selected on "not dead" and `reconnect` never
  cleared readiness, so every goAway renewal fed the fresh WebSocket
  `realtimeInput` mid-handshake (GitHub #15). Readiness is now cleared at
  `.closed` and in `reconnect`, sending selects on readiness, and speech
  during the window is held per language — a rolling ~3.2s of newest chunks,
  delivered once after the new setup, so a renewal mid-sentence loses
  nothing (R4) while a slow reconnect can't flush stale history into a
  fresh turn. A session error drops its held audio instead.
- **Audio interruptions and backgrounding** (phone call, Siri, app switch):
  the view model stops the sessions and resumes listening by itself when
  the app is active again — the user never has to know.
- **Permission denial** is re-explained on every tap of the button (the
  start path always goes through the permission gate), so a denied mic
  never becomes a silently dead app (R8).
- The launch/connecting phase shows "Verbinde…"; the red "Mikrofon
  pausiert" appears only for an actual mute (SPEC §4.3).
- **Connection quality is inferred, not read** — iOS exposes no public
  signal-strength API. `ConnectionQuality {good, degraded, silent,
  offline}` in the service: `NWPathMonitor` decides *offline*; while mic
  audio is streaming, a >3s gap in server events is *degraded* and >6s is
  *silent* (measured 2026-07-29 on 2-bar LTE: the uplink starves while
  the path stays "satisfied", so path monitoring alone is blind to it).
  Hysteresis — degrade immediately, recover after 3 consecutive good
  heartbeats — keeps the SPEC §4.5 banner from flickering.

## Accepted tradeoffs

- No offline fallback — the entire conversation needs a live connection.
- Language detection is the model's; short/noisy speech can misdetect, and
  the app does not try to out-guess it (SPEC §6).
- Preview API — shapes can change under us; the `.raw` logging and
  `Tools/l2probe.sh` exist to catch that quickly. (`Tools/livetest.py`, the
  Python twin, has been silent server-side since 2026-08-11 — #76, TESTING.md
  §L2 — so its failure is not evidence of an API change.)

## Duo readers

The [Duo architecture and display feasibility](duo.md) describe the two projections over the existing conversation owner, the tabletop fallback, the optional rear-camera light meter for partner caption contrast and the isolated demo clock.

Duo opens in Live captions. Both readers project the same committed turn through `DuoFrame`. The default OpenAI Realtime engine connects both language proxies to one `InterpreterHub`, which sends each audio chunk once on one WebSocket. The Debug device replay replaces the input tap with paced synthetic PCM and keeps the production converter, engine, commit logic and readers. It activates a playback-only audio session with muted output.

Soniox uses the same shared hub and two language proxies. The backend publishes one replaceable preview per token frame. The service combines it with finalized text for the active turn and delivers a single `ReaderDraft` to the conversation model. A reader selects its own language, keeps the last completed line while waiting and promotes the draft in place. Preview events cannot release a turn, change the committed transcript or enqueue speech.

`DuoCoverPolicy` tracks the hinge independently of audio. Holding the mic on an open Duo arms automatic cover presentation. Closing the device or entering owner settings removes the accessory. Selecting tabletop keeps the camera off. The accessory is attached to the owner reader. Its language pill opens settings and sits at the top center of the unfolded display. The partner scene observes the existing model and never starts another service.

### Hold-to-talk input

The owner control uses UIKit touch tracking inside the SwiftUI mic face. The first contact starts a generation-checked permission request. Lift, sliding out or cancellation invalidates the request. Inactivity, an audio interruption, leaving the view or opening settings revokes the hold. Neither a delayed grant nor an automatic resume can authorize another press.

On release the service invalidates its tap generation, removes the tap, stops the voice-processing engine, deactivates recording and disarms microphone recovery. The current response can finish for up to 30 seconds. Soniox gets one [manual finalization](https://docs.soniox.com/stt/rt/manual-finalization) per ready shared socket. Its final marker closes the current speech stream. Other providers receive a generated silent tail. Only audio already captured during a hold may drain from the connection buffer. A separate playback-only engine can speak the reply with input off. A new press can reuse the existing translation connection.
