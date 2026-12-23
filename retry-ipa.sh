#!/bin/bash
# Retry build IPA sampai dapat runner Mac GitHub (pool lagi langka).
# Sukses -> artifact diunduh ke ipa-out/ lalu script selesai.
cd ~/workspace/tabpen || exit 1
RUNNERS=(macos-15 macos-15-intel macos-26 macos-latest)
for attempt in $(seq 1 12); do
  runner=${RUNNERS[$(( (attempt-1) % ${#RUNNERS[@]} ))]}
  echo "== attempt $attempt runner $runner $(date '+%H:%M:%S')"
  url=$(gh workflow run build-ipa.yml -f runner="$runner" 2>&1 | tail -1)
  id=$(echo "$url" | grep -oE '[0-9]+$')
  if [ -z "$id" ]; then echo "dispatch gagal: $url"; sleep 120; continue; fi
  echo "run $id"
  if gh run watch "$id" --exit-status >/dev/null 2>&1; then
    echo "BUILD SUKSES run $id"
    rm -rf ipa-out && gh run download "$id" -n TabPen-unsigned-ipa -D ipa-out && ls -lh ipa-out
    exit 0
  fi
  echo "attempt $attempt gagal/batal, jeda 60 detik"
  sleep 60
done
echo "SEMUA ATTEMPT GAGAL"
exit 1
