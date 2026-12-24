#!/bin/bash
# Собирает и запускает выгрузку WeChat. Без ключей делает всё подряд: проверка, проба на трёх чатах, полная выгрузка, архив.
# С ключами запускает одно действие, например: bash run.command --check
cd "$(dirname "$0")" || exit 1
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Нужны инструменты Apple. Сейчас откроется окно, нажми «Установить», дождись конца и запусти ещё раз."
  xcode-select --install
  exit 1
fi
if [ ! -x wechat_export ] || [ wechat_export.swift -nt wechat_export ]; then
  echo "Собираю, это около минуты..."
  swiftc -swift-version 5 -suppress-warnings -O wechat_export.swift -o wechat_export || { echo "Не собралось. Пришли этот текст тому, кто дал скрипт."; exit 1; }
fi
[ $# -gt 0 ] && exec ./wechat_export "$@"

OUT="${WECHAT_OUT:-$HOME/wechat-export-full}"; DESK="${WECHAT_DESK:-$HOME/Desktop}"
step() { echo; echo "=== $1 ==="; }
pack() {
  # фото и страницы переписки идут в архив, а тяжёлые видео и документы остаются в папке files
  local zip="$DESK/wechat-rezultat-$(date +%d-%m-%H%M%S).zip"
  (cd "$(dirname "$OUT")" && zip -qr "$zip" "$(basename "$OUT")" -x "*/files/*" "*.part/*" "*-old-[0-9]*/*" "*/look/*") || { echo "Архив не собрался: нет места или доступа к Рабочему столу. Сама выгрузка цела: $OUT"; return 1; }
  echo "Архив на Рабочем столе: $(basename "$zip")"
  [ -d "$OUT/files" ] && echo "Видео и документы в архив не вошли, они лежат отдельно: $OUT/files"
  return 0
}

step "Шаг 1 из 3. Проверка доступа"
./wechat_export --out "$OUT" --check || exit 1
if [ ! -f "$OUT/proba-ok" ]; then
  step "Шаг 2 из 3. Список всех чатов и проба на трёх чатах"
  code=0; ./wechat_export --out "$OUT" --trial || code=$?
  if [ $code -ne 0 ]; then
    if [ $code -eq 3 ]; then pack; echo "Проба не прошла, полную выгрузку не запускаю. Пришли архив тому, кто дал скрипт."
    else echo "Проба прервалась. Прочитай выше строку со словом СТОП, исправь и запусти эту же строку ещё раз."; fi
    exit $code
  fi
  touch "$OUT/proba-ok"
fi
step "Шаг 3 из 3. Полная выгрузка"
code=0; ./wechat_export --out "$OUT" || code=$?
case $code in
  0) pack || exit 1; echo "ГОТОВО. Сняты все чаты, замечаний нет. Пришли архив.";;
  5) pack || exit 1; echo "ГОТОВО. Сняты все чаты, которые открываются. Есть замечания, они выше в разделе «Проблемы». Пришли архив."; code=0;;
  4) pack; echo "СНЯТО НЕ ВСЁ, список в конце отчёта. Запусти эту же строку ещё раз, готовые чаты заново не снимаются.";;
  *) echo "Выгрузка прервалась. Запусти эту же строку ещё раз, она продолжит с того же места.";;
esac
exit $code
