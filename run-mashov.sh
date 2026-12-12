#!/data/data/com.termux/files/usr/bin/sh
# Keeps the Mashov bridge running: restarts it 60 seconds after any crash.
cd "$HOME/jarvis-bridge"
while true; do
  python -W ignore mashov.py >> mashov.log 2>&1
  tail -c 200000 mashov.log > mashov.log.tmp && mv mashov.log.tmp mashov.log
  sleep 60
done
