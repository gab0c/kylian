#!/bin/sh
# Stands in for kylian-dictate. The profile argument picks the outcome.
trap '' PIPE # The addon may hang up at any moment.
log() { echo "$1" >>"$KYLIAN_TEST_LOG"; }

if [ "$2" = unavailable ]; then printf 'error:No microphone.\0'; exit; fi
printf 'listening\0' 2>/dev/null
if [ "$2" = preview ]; then
  printf 'preview:First words\0' 2>/dev/null
  sleep 0.1
  printf 'preview:First words and café 🎉\0' 2>/dev/null
elif [ "$2" = longpreview ]; then
  printf 'preview:alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma café 🎉\0' 2>/dev/null
fi
read -r line || { log cancelled; exit; }
log "$line"
case $2 in
  slow) sleep 0.4; printf 'text:slow text\0' 2>/dev/null ;;
  preview) sleep 0.25; printf 'text:First words and café 🎉!\0' 2>/dev/null ;;
  longpreview) printf 'text:long final\0' 2>/dev/null ;;
  error) printf 'error:No speech.\0' ;;
  crash) exit 1 ;;
  *) printf 'text:café 🎉\0' ;;
esac
if read -r line; then log "$line"; else log "not inserted"; fi
