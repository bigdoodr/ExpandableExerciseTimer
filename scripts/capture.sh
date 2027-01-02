#!/usr/bin/env bash
# Captures the App Store screenshots (3.0, plus 3.1's scenes 11 to 13): runs ScreenshotTests on
# each simulator, then the Mac window captures, and writes PNGs named <device>_<lang>_<NN>_<scene>.png into OUT_DIR.
#
# Usage:  scripts/capture.sh                 all devices
#         SCENES_ONLY="01 07" scripts/capture.sh ipad13   only those scenes
#         scripts/capture.sh iphone63 ipad13 only these tags (iphone63 iphone69 duo_outer duo_inner ipad13 mac)
#         DEVICE_NAME="iPhone 17 Pro" scripts/capture.sh iphone63   another simulator for a single tag
#
# App Store Connect requires the 6.3"/6.1" size (Dynamic Island, medium: 1206x2622 or 1179x2556) and
# scales it down for smaller iPhones. 6.9" (iphone69) is optional, so `scripts/capture.sh` with no
# tags skips it; name it to capture it.
#
# The app must be a DEBUG build: screenshot mode is compiled out of Release.
#
# Two ways to capture, per device (the MODE column below):
#   test    runs ScreenshotTests under `xcodebuild test`. Fine for iPhone and the Duo's outer display.
#   direct  runs scripts/capture_direct.sh, which installs the app on the simulator YOU have set up
#           (booted, unfolded, rotated) and drives each scene with launch arguments. Used for the Duo's
#           inner display and the iPad, because `xcodebuild test` runs on a CLONE of the simulator: the
#           clone boots folded (Duo) and doesn't inherit the 9:41 status-bar override (iPad). It asks
#           you to press Return once the simulator is ready, and (unlike the other scripts) replaces
#           files in the output folder with `mv -f` when it can.
#           It can't make the scrolled 07b_recapLog shot, which needs a swipe.
set -euo pipefail

# ---------------- CONFIG ----------------
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_ARGS=(-project "$REPO/ExerciseTimer.xcodeproj")
SCHEME="ExerciseTimer"
UITEST_CLASS="ExerciseTimerUITests/ScreenshotTests"
LANGS=(en)
OUT_DIR="${OUT_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/ClaudeCoWork/Personal-App-Development/EET/raw}"
WORK_DIR="${WORK_DIR:-/tmp/eet-capture}"

# scene number -> test method / scene name (see ScreenshotTests.swift). Plain functions, because
# macOS ships bash 3.2, which has no associative arrays.
test_for() {
  case "$1" in
    01) echo test01_plan ;;          02) echo test02_manualSet ;;   03) echo test03_superset ;;
    04) echo test04_timedSuperset ;; 05) echo test05_restLog ;;     06) echo test06_overview ;;
    07) echo test07_recap ;;         08) echo test08_routines ;;    09) echo test09_timer ;;
    10) echo test10_createPlan ;;    11) echo test11_library ;;     12) echo test12_videoSet ;;
    13) echo test13_browse ;;
  esac
}
scene_for() { test_for "$1" | sed -E 's/^test[0-9]+_//'; }

# tag | simulator name | orientation | fold state the Duo must be in ("-" = none) | scenes | mode
# Use the exact simulator names shown in Device Hub. For `direct` devices the orientation is what you
# rotate the simulator to yourself (landscape: 2853x2007 Duo inner, 2752x2064 iPad).
DEVICES=(
  "iphone63|iPhone 18 Pro|portrait|-|01 02 03 04 05 06 07 08 09 10 11 12 13|test"
  "iphone69|iPhone 18 Pro Max|portrait|-|01 02 03 04 05 06 07 08 09 10 11 12 13|test"
  "duo_outer|iPhone Duo|portrait|folded (outer display)|01 02 03 04 05 07 12|test"
  "duo_inner|iPhone Duo|landscape|unfolded (inner display)|01 02 03 05 06 07 12|direct"
  "ipad13|iPad Pro 13-inch (M5)|landscape|-|01 02 06 07 08 11 12 13|direct"
)
# Mac: window captures of these scenes (screencapture -l), window sized for 2880x1800 on a Retina display.
MAC_SCENES="01 02 03 06 07 08 11 12 13"
# Expected pixel size per tag, checked after export (App Store Connect screenshot specifications).
expect_for() {
  case "$1" in
    iphone63)  echo 1206x2622 ;;   # 6.3": 1206x2622 and 1179x2556 are accepted (the required size)
    iphone69)  echo 1320x2868 ;;   # 6.9": 1260x2736, 1290x2796 and 1320x2868 are all accepted (optional)
    duo_outer) echo 1398x2034 ;;
    duo_inner) echo 2853x2007 ;;   # the plan also allows 2670x1878 raw
    ipad13)    echo 2064x2752 ;;
    mac)       echo "2880x1800 2560x1600" ;;   # either App Store size; the app picks the one that fits
  esac
}
# ----------------------------------------

WANT=("$@")
wanted() { [[ ${#WANT[@]} -eq 0 ]] && [[ "$1" != iphone69 ]] && return 0; [[ ${#WANT[@]} -eq 0 ]] && return 1; local t; for t in "${WANT[@]}"; do [[ "$t" == "$1" ]] && return 0; done; return 1; }

mkdir -p "$OUT_DIR" "$WORK_DIR"
SIZE_PROBLEMS=()

check_size() {  # file tag
  local got want; want="$(expect_for "$2")"
  got=$(sips -g pixelWidth -g pixelHeight "$1" | awk '/pixelWidth/{w=$2}/pixelHeight/{h=$2}END{print w"x"h}')
  echo "  $(basename "$1")  $got"
  if [[ -n "$want" && " $want " != *" $got "* ]]; then SIZE_PROBLEMS+=("$(basename "$1"): got $got, expected $want"); fi
  # A black frame (e.g. the Duo's inner display while folded) compresses to almost nothing.
  if [[ $(stat -f%z "$1") -lt 40000 ]]; then SIZE_PROBLEMS+=("$(basename "$1"): looks blank ($(stat -f%z "$1") bytes)"); fi
}

run_simulator() {
  local TAG="$1" NAME="$2" ORIENT="$3" FOLD="$4" SCENES="$5"
  SCENES="${SCENES_ONLY:-$SCENES}"   # SCENES_ONLY="01 02" re-captures just those scenes
  local UDID
  UDID=$(xcrun simctl list devices available -j | python3 -I -c "import json,sys; m=[d['udid'] for r in json.load(sys.stdin)['devices'].values() for d in r if d['name']==sys.argv[1]]; print(m[-1] if m else '')" "$NAME")
  if [[ -z "$UDID" ]]; then
    echo "✗ $TAG: no simulator named '$NAME'. Rerun with DEVICE_NAME=\"<name>\" scripts/capture.sh $TAG, using one of:"
    xcrun simctl list devices available | grep -E "iPhone|iPad" | sed -E 's/ \([0-9A-F-]{36}\).*//; s/^ */  /'
    SIZE_PROBLEMS+=("$TAG: skipped, no simulator named '$NAME'")
    return 0
  fi
  xcrun simctl boot "$UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
  xcrun simctl status_bar "$UDID" override --time "9:41" \
    --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null \
    || echo "note: status bar override not available for $NAME"

  # Duo: set the fold state in Device Hub before capturing that display.
  if [[ "$FOLD" != "-" ]]; then
    read -r -p "Set '$NAME' to $FOLD in Device Hub, then press Return… " _ || echo "(no terminal: continuing; the size check below flags a wrong fold state)"
  fi

  local ONLY=() n
  for n in $SCENES; do ONLY+=(-only-testing:"$UITEST_CLASS/$(test_for "$n")"); done

  for LANG_CODE in "${LANGS[@]}"; do
    local RESULT="$WORK_DIR/${TAG}_${LANG_CODE}.xcresult" EXPORT="$WORK_DIR/${TAG}_${LANG_CODE}_export"
    rm -rf "$RESULT" "$EXPORT"; mkdir -p "$EXPORT"
    echo "▶︎ $TAG ($NAME) [$LANG_CODE] $ORIENT scenes: $SCENES"

    TEST_RUNNER_SCREENSHOT_DEVICE="$TAG" \
    TEST_RUNNER_SCREENSHOT_LANG="$LANG_CODE" \
    TEST_RUNNER_SCREENSHOT_ORIENTATION="$ORIENT" \
    # A failed scene shouldn't lose the others: export what passed, and list the failure at the end.
    if ! xcodebuild test "${PROJECT_ARGS[@]}" -scheme "$SCHEME" -configuration Debug \
      -destination "platform=iOS Simulator,id=$UDID" \
      "${ONLY[@]}" -resultBundlePath "$RESULT" -quiet; then
      SIZE_PROBLEMS+=("$TAG [$LANG_CODE]: some scenes failed (see 'Failing tests' above); the rest were exported")
    fi

    xcrun xcresulttool export attachments --path "$RESULT" --output-path "$EXPORT"

    # Attachments are named NN_scene; export them as <device>_<lang>_<NN>_<scene>.png.
    python3 -I - "$EXPORT" "$OUT_DIR" "$TAG" "$LANG_CODE" <<'PY'
import json, pathlib, re, shutil, struct, subprocess, sys

def strip_exif(path):
    """Rewrites the PNG without its eXIf chunk; returns the orientation tag it carried (1 = none)."""
    data = path.read_bytes()
    chunks, pos, orientation = [], 8, 1
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        if kind == b"eXIf":
            t = data[pos + 8:pos + 8 + length]
            e = "<" if t[:2] == b"II" else ">"
            off = struct.unpack(e + "I", t[4:8])[0]
            for k in range(struct.unpack(e + "H", t[off:off + 2])[0]):
                entry = t[off + 2 + 12 * k:off + 14 + 12 * k]
                if struct.unpack(e + "H", entry[:2])[0] == 0x112:
                    orientation = struct.unpack(e + "H", entry[8:10])[0]
        else:
            chunks.append(data[pos:pos + 12 + length])
        pos += 12 + length
    path.write_bytes(data[:8] + b"".join(chunks))
    return orientation

def normalize(path):
    """XCUITest saves landscape screenshots as unrotated portrait pixels plus an EXIF orientation
    tag. App Store Connect reads the pixels, so rotate them for real and drop the tag (sips keeps
    the tag when it rotates, so it is stripped again afterwards)."""
    degrees = {3: 180, 6: 90, 8: 270}.get(strip_exif(path))
    if degrees:
        subprocess.run(["sips", "-r", str(degrees), str(path)], check=True, capture_output=True)
        strip_exif(path)

src, dst, tag, lang = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3], sys.argv[4]
for test in json.loads((src / "manifest.json").read_text()):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", a["exportedFileName"])
        name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}(?=\.\w+$)", "", name)   # strip index/UUID suffix
        stem = pathlib.Path(name).stem
        if not re.match(r"^\d{2}[a-z]?_", stem):
            continue                                                  # ignore anything that isn't a capture
        out = dst / f"{tag}_{lang}_{stem}.png"
        shutil.copy(src / a["exportedFileName"], out)
        normalize(out)
        print(out)
PY
  done


  for f in "$OUT_DIR/${TAG}_"*.png; do [[ -e "$f" ]] && check_size "$f" "$TAG"; done
}

# Hands a device to scripts/capture_direct.sh (zsh), which does its own build, 9:41 override, size check
# and prompt. Needs a terminal.
run_direct() {
  local TAG="$1" NAME="$2" SCENES="$3" n list=""
  SCENES="${SCENES_ONLY:-$SCENES}"
  for n in $SCENES; do list+="$n:$(scene_for "$n") "; done
  echo "▶︎ $TAG ($NAME): capture_direct.sh, scenes: ${list% }"
  REPO="$REPO" DEVICE_NAME="$NAME" PREFIX="$TAG" SCENES="${list% }" zsh "$REPO/scripts/capture_direct.sh"
}

run_mac() {
  local TAG=mac
  local MAC_LIST="${SCENES_ONLY:-$MAC_SCENES}"   # SCENES_ONLY="06" re-captures just those scenes
  echo "▶︎ mac scenes: $MAC_LIST"
  local DD="$WORK_DIR/mac-dd"
  xcodebuild "${PROJECT_ARGS[@]}" -scheme "$SCHEME" -configuration Debug \
    -destination "platform=macOS" -derivedDataPath "$DD" -quiet build
  local APP BIN
  APP=$(find "$DD/Build/Products/Debug" -maxdepth 1 -name "*.app" | head -1)
  BIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Contents/Info.plist")"

  local n NAME_OF PID WID W H
  # Needs Screen Recording (screencapture) and Accessibility (window sizing) permission for the
  # app running this script, and an unlocked display.
  screencapture -x "$WORK_DIR/.probe.png" 2>/dev/null || { echo "Mac capture needs Screen Recording permission and an unlocked display; skipping."; return 1; }
  # macOS keeps a window out of the Dock's space, and with the Dock showing, a 1512x982 display has
  # about 884 points of height: too few for a 1440x900-point (2880x1800-pixel) window.
  if [[ "$(defaults read com.apple.dock autohide 2>/dev/null)" != 1 && -z "${KEEP_DOCK:-}" ]]; then
    echo "Hide the Dock first: press Option-Command-D, then run this again. Press it again when the"
    echo "captures are done to bring the Dock back. (KEEP_DOCK=1 skips this check.)"
    return 1
  fi
  trap 'pkill -x "$(basename "$BIN")" 2>/dev/null || true' RETURN
  for n in $MAC_LIST; do
    NAME_OF="$(scene_for "$n")"
    pkill -x "$(basename "$BIN")" 2>/dev/null || true
    "$BIN" -screenshotMode -screenshotScene "$NAME_OF" -AppleLanguages "(en)" >/dev/null 2>&1 &
    PID=$!
    sleep 4
    # The video scene streams its clip from the website; give it time to start playing.
    if [[ "$NAME_OF" == videoSet ]]; then sleep "${VIDEO_WAIT:-10}"; fi
    # In screenshot mode the app sizes its own window to the biggest App Store size that fits the
    # screen (2880x1800, or 2560x1600 on a display scaled for larger text), so this needs no
    # Accessibility permission.
    sleep 2
    WID=$(swift "$REPO/scripts/windowid.swift" "$PID")
    screencapture -o -x -l"$WID" "$OUT_DIR/${TAG}_en_${n}_${NAME_OF}.png"
    kill "$PID" 2>/dev/null || true
    check_size "$OUT_DIR/${TAG}_en_${n}_${NAME_OF}.png" "$TAG"
  done
}

for entry in "${DEVICES[@]}"; do
  IFS='|' read -r TAG NAME ORIENT FOLD SCENES MODE <<<"$entry"
  wanted "$TAG" || continue
  # DEVICE_NAME picks another simulator when exactly one tag is named.
  if [[ -n "${DEVICE_NAME:-}" && ${#WANT[@]} -eq 1 ]]; then NAME="$DEVICE_NAME"; fi
  if [[ "$MODE" == direct ]]; then run_direct "$TAG" "$NAME" "$SCENES"; else run_simulator "$TAG" "$NAME" "$ORIENT" "$FOLD" "$SCENES"; fi
done
wanted mac && run_mac

echo
if [[ ${#SIZE_PROBLEMS[@]} -gt 0 ]]; then
  echo "⚠︎ Files that don't match the expected size:"; printf '  %s\n' "${SIZE_PROBLEMS[@]}"
else
  echo "All captured files match their expected pixel sizes."
fi
echo "Done. Raw captures are in $OUT_DIR"
