#!/bin/bash
# Проверяет сборщик фото на настоящем буфере обмена Мака, картинки выдуманные
cd "$(dirname "$0")"
sw_vers -productVersion
W=$PWD/work; mkdir -p "$W"; R=~/wechat-foto; mkdir -p $R; cp sborshik.js $R/
python3 - "$W" <<'PY'
import os, struct, sys, zlib
def png(path, w, h):
    c = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    rows = b''.join(b'\0' + os.urandom(w * 3) for _ in range(h))
    open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + c(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + c(b'IDAT', zlib.compress(rows, 1)) + c(b'IEND', b''))
for i in range(1, 8): png(f'{sys.argv[1]}/p{i}.png', 1200, 900)
png(f'{sys.argv[1]}/small.png', 200, 150)
PY
for i in 1 5; do sips -s format jpeg "$W/p$i.png" --out "$W/p$i.jpg" >/dev/null; done
cp "$W/p1.jpg" "$W/фото из чата 1.jpg"; cp "$W/p2.png" "$W/без расширения"
echo hello > "$W/a.txt"
put() { osascript -l JavaScript put.js "$@" >/dev/null || echo "put не сработал: $*"; sleep 3; }
bad=0; ok() { if eval "$2"; then echo "OK   $1"; else echo "FAIL $1"; bad=1; fi; }
start() { osascript -l JavaScript $R/sborshik.js "$1" > "$W/$2.log" 2>&1 & P=$!; sleep 4; }
stop() { touch $R/STOP; for _ in $(seq 20); do kill -0 $P 2>/dev/null || break; sleep 0.5; done; ok "сборщик остановился по STOP" "! kill -0 $P 2>/dev/null"; cat "$W/$1.log"; }

A="Тест、群聊 it's 5"
start "$A" one
put file "$W/фото из чата 1.jpg"
put file "$W/без расширения"
put file "$W/без расширения"
put text "просто текст"
put file "$W/a.txt"
put png "$W/p3.png"
put tiff "$W/p4.png"
put jpeg "$W/p5.jpg"
put file "$W/small.png"
# файл дописывается уже после копирования
head -c 500000 "$W/p6.png" > "$W/slow.png"
( for k in 1 2 3 4 5 6; do sleep 0.15; tail -c +$((500001 + (k-1)*600000)) "$W/p6.png" | head -c 600000 >> "$W/slow.png"; done ) &
osascript -l JavaScript put.js file "$W/slow.png" >/dev/null; sleep 5
stop one
D="$R/$A"; ls -l "$D"; cat "$D/spisok.tsv"
ok "001 оригинал байт в байт" 'cmp "$D/001.jpg" "$W/p1.jpg"'
ok "002 расширение по содержимому" 'cmp "$D/002.png" "$W/p2.png"'
ok "003 картинка из буфера png" 'cmp "$D/003.png" "$W/p3.png"'
ok "004 картинка только tiff открывается" '[ "$(sips -g pixelWidth "$D"/004.* | awk "/pixelWidth/{print \$2}")" = 1200 ]'
ok "005 картинка из буфера jpeg" 'cmp "$D/005.jpg" "$W/p5.jpg"'
ok "006 маленькая видна по размеру" 'grep -q "^006.png.200x150" "$D/spisok.tsv"'
ok "007 дописанный файл целый" 'cmp "$D/007.png" "$W/p6.png"'
ok "повтор отмечен один раз" '[ $(grep -c "повтор$" "$D/spisok.tsv") = 1 ]'
ok "сохранено ровно 7" '[ $(grep -c "сохранено$" "$D/spisok.tsv") = 7 ]'

start "$A" two
put file "$W/p7.png"
stop two
ok "после перезапуска номер 008" 'cmp "$D/008.png" "$W/p7.png"'

start "Второй чат" three
put file "$W/p7.png"
stop three
ok "второй чат нумеруется с 001" 'cmp "$R/Второй чат/001.png" "$W/p7.png"'

(cd ~ && zip -qr "$W/wechat-foto.zip" wechat-foto) && ok "архив целый" 'unzip -tq "$W/wechat-foto.zip"'
exit $bad
