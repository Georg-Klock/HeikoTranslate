#!/usr/bin/env python3
"""Exercise the installed Debug Duo app with two synthetic utterances on an iPhone."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

BUNDLE = "com.klock.heikotranslate.duo"
UTTERANCES = [
    ("de", "Anna", "Guten Morgen. Kann ich hier mit der Karte bezahlen?"),
    ("en", "Samantha", "Of course. Would you like a receipt?"),
]


def run(device, both_displays=False, setup_key=False, engine="openai-realtime"):
    run_id = str(uuid.uuid4())
    control = ["xcrun", "devicectl", "--timeout", "25", "device"]
    container = ["--device", device, "--domain-type", "appDataContainer",
                 "--domain-identifier", BUNDLE]
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        for lang, voice, words in UTTERANCES:
            name = f"duo-replay-{lang}.wav"
            # File rendering only. The Mac never plays these utterances.
            subprocess.run(["say", "-v", voice, "--file-format=WAVE", "--data-format=LEI16@16000",
                            "-o", str(directory / name), words], check=True)
            subprocess.run(control + ["copy", "to", *container, "--source", str(directory / name),
                                      "--destination", f"Documents/{name}"], check=True, capture_output=True)
        subprocess.run(control + ["process", "launch", "--terminate-existing", "--device", device, "--", BUNDLE,
                                  "-DuoRealtimeReplay", "-DuoReplayID", run_id,
                                  *(["-DuoBothDisplays"] if both_displays else []),
                                  *(["-DuoRequireKey"] if setup_key else []),
                                  "-settings.homeLang", "de", "-settings.partnerLang", "en",
                                  "-settings.engine", engine], check=True, capture_output=True)
        result = directory / "result.json"
        deadline = time.monotonic() + (900 if setup_key else 85)
        while time.monotonic() < deadline:
            time.sleep(3)
            copied = subprocess.run(control + ["copy", "from", *container, "--source",
                                    "Documents/duo-replay-result.json", "--destination", str(result)],
                                    capture_output=True)
            if copied.returncode == 0:
                report = json.loads(result.read_text())
                if report.get("run") == run_id:
                    break
        else:
            sys.exit("No matching device result. Check that the iPhone is unlocked and reachable.")
    report.pop("run")
    print(json.dumps(report, indent=2, ensure_ascii=False))
    if report.get("presses") != 2 or report.get("releases") != 2 or not report.get("inputOff"):
        return 1
    if both_displays and not all({1, 2} <= set(report.get(side, [])) for side in ("innerCounts", "coverCounts")):
        return 1
    if engine == "soniox" and both_displays:
        if not report.get("autoActivated") or any(
            len(report.get(key, [])) != 2 or min(report[key]) <= 0
            for key in ("innerDraftUpdates", "coverDraftUpdates", "translationLeadMS")
        ):
            return 1
    turns = report["turns"]
    if not (report["result"] == "finished" and report["engine"] == engine
            and report["completedInputs"] == 2 and report["handshake"] and report["serviceStarts"] == 1
            and [turn["speaker"] for turn in turns] == ["de", "en"]):
        return 1
    # Require the distinguishing concepts on both readers. Keep the actual wording
    # in the report for human review, since a translation can have valid synonyms.
    return int(not ("kart" in turns[0]["de"].lower() and "card" in turns[0]["en"].lower()
                    and "receipt" in turns[1]["en"].lower()
                    and any(word in turns[1]["de"].lower() for word in ("beleg", "quittung", "bon"))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Local devicectl device selector")
    parser.add_argument("--engine", choices=["openai-realtime", "soniox"], default="openai-realtime")
    parser.add_argument("--both-displays", action="store_true", help="Use the on-device camera light meter and verify both readers")
    parser.add_argument("--setup-key", action="store_true", help="Wait for OpenAI key entry on the iPhone before replay")
    args = parser.parse_args()
    if args.setup_key and args.engine != "openai-realtime":
        parser.error("--setup-key requires --engine openai-realtime")
    try:
        sys.exit(run(args.device, args.both_displays, args.setup_key, args.engine))
    except subprocess.CalledProcessError:
        sys.exit("Fixture generation, device copy or launch failed. Check the installed Debug build and device.")
