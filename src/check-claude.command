#!/bin/bash
# Просит Claude на этом Маке проверить готовую выгрузку: он сам открывает чаты в WeChat и сверяет их с тем, что снято.
# Claude может только читать папку выгрузки и делать снимки WeChat через look.sh. Писать, удалять и выходить в сеть он не может.
cd "$(dirname "$0")" || exit 1
HERE="$PWD"; OUT="$HOME/wechat-export-full"
[ -f "$OUT/base.csv" ] || { echo "Сначала сделай выгрузку: bash run.command"; exit 1; }
[ -x wechat_export ] || { echo "Сначала запусти: bash run.command --check"; exit 1; }
C=$(command -v claude || ls "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude 2>/dev/null | head -1)
[ -n "$C" ] || { echo "На этом Маке нет Claude для Терминала. Как поставить, написано в инструкции, раздел «Проверка Клодом»."; exit 1; }
"$C" --help 2>/dev/null | grep -q -- '--restricted' || { echo "Claude устарел. Набери: claude update, потом запусти проверку снова."; exit 1; }
echo "Claude будет открывать чаты в WeChat и смотреть их снимки."
echo "Снимки и тексты переписки при этом уйдут в Anthropic через твой аккаунт Claude."
read -r -p "Продолжить? Набери да и нажми Enter: " A
case "$A" in да|Да|ДА|yes|y) ;; *) echo "Проверку не запускаю."; exit 0;; esac
cat > "$OUT/look.sh" <<EOF
#!/bin/bash
# Только снимки WeChat для проверки, ничего другого отсюда не запустить.
case "\$1" in --look|--look-list) ;; *) echo "Можно только --look и --look-list"; exit 2;; esac
for a in "\$@"; do case "\$a" in --look|--look-list|--oldest|--screens|[0-9]*) ;; *) echo "Лишний ключ \$a"; exit 2;; esac; done
exec "$HERE/wechat_export" "\$@"
EOF
chmod +x "$OUT/look.sh"
cd "$OUT" || exit 1
echo "Проверяю. Это надолго, WeChat не трогай и не закрывай."
export BASH_DEFAULT_TIMEOUT_MS=900000 BASH_MAX_TIMEOUT_MS=1800000
"$C" -p --restricted --strict-mcp-config --no-session-persistence --tools "Read,Grep,Glob,Bash" --allowedTools "Read,Grep,Glob,Bash(./look.sh:*)" < "$HERE/check-claude.md" | tee "$OUT/проверка-клодом.txt"
if [ "${PIPESTATUS[0]}" != 0 ]; then
  echo "Проверка не закончена. Если выше написано про вход, набери: $C auth login, войди в свой аккаунт и запусти проверку снова."
  exit 1
fi
echo "Итог сохранён: $OUT/проверка-клодом.txt"
