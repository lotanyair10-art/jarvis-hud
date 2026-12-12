#!/data/data/com.termux/files/usr/bin/sh
# Jarvis ⇄ Mashov bridge – Termux (Android) setup. Contains no secrets: they are typed on the phone.
# Run once in Termux, after setup-android.sh (it reuses its folder and the Jarvis address/code):
#   curl -sL https://raw.githubusercontent.com/lotanyair10-art/jarvis-hud/main/setup-mashov.sh | sh
set -e
SRC="https://raw.githubusercontent.com/lotanyair10-art/jarvis-hud/main"
DIR="$HOME/jarvis-bridge"
command -v python >/dev/null 2>&1 || pkg install -y python >/dev/null
mkdir -p "$DIR" "$HOME/.termux/boot"
echo ">> Downloading the Mashov bridge (standard Python only, nothing to install)..."
curl -sL "$SRC/mashov.py?t=$(date +%s)" -o "$DIR/mashov.py"
curl -sL "$SRC/run-mashov.sh?t=$(date +%s)" -o "$DIR/run-mashov.sh"; chmod +x "$DIR/run-mashov.sh"
touch "$DIR/.env"; chmod 600 "$DIR/.env"
if ! grep -q '^MASHOV_USERNAME=' "$DIR/.env"; then
  echo ""
  printf "Mashov school code (סמל מוסד, 6 digits): "; read MS < /dev/tty
  printf "Mashov username: "; read MU < /dev/tty
  printf "Mashov password: "; stty -echo < /dev/tty; read MP < /dev/tty; stty echo < /dev/tty; echo ""
  { echo "MASHOV_SCHOOL=$MS"; echo "MASHOV_USERNAME=$MU"; echo "MASHOV_PASSWORD=$MP"; echo "MASHOV_DRY_RUN=1"; } >> "$DIR/.env"
fi
if ! grep -q '^JARVIS_TOKEN=' "$DIR/.env"; then
  printf "Jarvis access code (the bot sent it to you on Telegram): "; read JT < /dev/tty
  { echo "JARVIS_URL=https://script.google.com/macros/s/AKfycbxXuof7eOPvrA-_p1tpX5vvnFf2mRz9Kl4HqBu_s0iJBXmtgUXsASODqERca7EbDC0B/exec"; echo "JARVIS_TOKEN=$JT"; } >> "$DIR/.env"
fi
echo ""; echo ">> Checking the Mashov login..."
(cd "$DIR" && python mashov.py --probe) || { echo "!! Mashov login failed: check school code, username and password in $DIR/.env"; exit 1; }
printf '#!/data/data/com.termux/files/usr/bin/sh\ntermux-wake-lock\nnohup %s/run-mashov.sh >/dev/null 2>&1 &\n' "$DIR" > "$HOME/.termux/boot/jarvis-mashov"
chmod +x "$HOME/.termux/boot/jarvis-mashov"
termux-wake-lock 2>/dev/null || true
pkill -f "run-mashov.sh" 2>/dev/null || true
pkill -f "mashov.py" 2>/dev/null || true
sleep 1
nohup "$DIR/run-mashov.sh" >/dev/null 2>&1 &
echo ""
echo ">> Done. The Mashov bridge is running in TEST MODE (MASHOV_DRY_RUN=1): nothing is sent to Mashov yet."
echo ">> When Jarvis's questions look right, turn it on for real:"
echo "     sed -i 's/^MASHOV_DRY_RUN=1/MASHOV_DRY_RUN=0/' $DIR/.env && pkill -f mashov.py"
