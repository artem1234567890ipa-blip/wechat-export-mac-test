#!/bin/bash
# Собирает и запускает выгрузку WeChat. Ключи передаются дальше, например: bash run.command --check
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
exec ./wechat_export "$@"
