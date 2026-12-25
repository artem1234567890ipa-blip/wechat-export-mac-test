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
echo hello > "$W/a.txt"; mkdir -p "$W/b"; echo другой > "$W/b/a.txt"; head -c 3000000 /dev/urandom > "$W/видео 1.mp4"; head -c 5000 /dev/urandom > "$W/x.dat"; : > "$W/empty.pdf"
put() { osascript -l JavaScript put.js "$@" >/dev/null || echo "put не сработал: $*"; sleep 3; }
bad=0; ok() { if eval "$2"; then echo "OK   $1"; else echo "FAIL $1"; bad=1; fi; }
start() { osascript -l JavaScript $R/sborshik.js "$1" $3 > "$W/$2.log" 2>&1 & P=$!; sleep 4; }
stop() { touch $R/STOP; for _ in $(seq 20); do kill -0 $P 2>/dev/null || break; sleep 0.5; done; ok "сборщик остановился по STOP" "! kill -0 $P 2>/dev/null"; cat "$W/$1.log"; }

A="Тест、群聊 it's 5"
start "$A" one
put file "$W/фото из чата 1.jpg"
put file "$W/без расширения"
put file "$W/без расширения"
put text "просто текст"
put file "$W/a.txt"
put file "$W/b/a.txt"
put file "$W/видео 1.mp4"
put file "$W/x.dat"
put file "$W/empty.pdf"; sleep 1
put file "$W/b"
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
ok "сохранено ровно 10: 7 фото и 3 файла" '[ $(grep -c "сохранено$" "$D/spisok.tsv") = 10 ]'
ok "документ под своим именем" 'cmp "$D/fayly/a.txt" "$W/a.txt"'
ok "тёзка получил номер" 'cmp "$D/fayly/a (2).txt" "$W/b/a.txt"'
ok "видео байт в байт" 'cmp "$D/fayly/видео 1.mp4" "$W/видео 1.mp4"'
ok "служебный, пустой и папка не взяты" '[ $(ls "$D/fayly" | wc -l) -eq 3 ]'
ok "обычный текст не записан" '! test -e "$D/golosovye.txt"'

start "$A" two
put file "$W/p7.png"
stop two
ok "после перезапуска номер 008" 'cmp "$D/008.png" "$W/p7.png"'

start "Второй чат" three
put file "$W/p7.png"
stop three
ok "второй чат нумеруется с 001" 'cmp "$R/Второй чат/001.png" "$W/p7.png"'

start "Второй чат" four golos
put text "Привет, it's 语音 100% \\n"
put text "второе"
stop four
ok "голосовые текстом" '[ "$(cat "$R/Второй чат/golosovye.txt")" = "$(printf "%s\n\n%s" "Привет, it'"'"'s 语音 100% \\\\n" "второе")" ]'

# команда из шага 4 на поддельной папке WeChat
M=~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_fake/msg; mkdir -p $M/video/2026-12 $M/file/2026-12
cp "$W/видео 1.mp4" $M/video/2026-12/; cp "$W/a.txt" "$M/file/2026-12/счёт 1.txt"
bash step4.sh; bash step4.sh
ok "страховочная копия" 'cmp ~/wechat-fayly/wxid_fake/video/2026-12/"видео 1.mp4" "$W/видео 1.mp4" && cmp ~/wechat-fayly/wxid_fake/file/2026-12/"счёт 1.txt" "$W/a.txt" && [ $(find ~/wechat-fayly -type f | wc -l) -eq 2 ]'

(cd ~ && zip -qr "$W/wechat-foto.zip" wechat-foto) && ok "архив целый" 'unzip -tq "$W/wechat-foto.zip"'
exit $bad
