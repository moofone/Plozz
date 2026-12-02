#!/bin/bash
# usage: shot.sh name hash [w h]  — screenshot of the built mockup into shots/name.png
HERE="$(cd "$(dirname "$0")" && pwd)"
CH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
"$CH" --headless=new --user-data-dir="$HERE/history/.chrome-shot-$1" --hide-scrollbars --window-size=${3:-2000},${4:-1240} --virtual-time-budget=4000 --screenshot="$HERE/shots/$1.png" "file://$HERE/../live-tv-liquid-glass.html?v=$RANDOM#$2" >/dev/null 2>&1
