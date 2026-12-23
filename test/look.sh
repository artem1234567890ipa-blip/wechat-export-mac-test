#!/bin/bash
# Проверка режима --look: по каждому номеру из базы открылся именно этот чат, выгрузка при этом не изменилась.
D=$1; B=$(cat $D/base.json $D/base.csv $D/progress.json | shasum); bad=0
./wechat_export --out $D --look-list || bad=1
while IFS=$'\t' read -r n name; do
  for o in "" --oldest; do
    ./wechat_export --out $D --look $n $o > look.log; grep "Снимок" look.log | tail -1
    grep -qF "чат «$name»" look.log || { echo "ПРОВЕРКА ОТКРЫЛА НЕ ТО: $n $name $o"; tail -5 look.log; bad=1; }
  done
done < <(python3 - $D <<'P'
import csv, sys
for r in csv.reader(open(sys.argv[1] + "/base.csv", encoding="utf-8-sig"), delimiter=";"):
    if r[0] != "№" and r[2] != "папка":
        print(r[0] + "\t" + r[1])
P
)
[ "$B" = "$(cat $D/base.json $D/base.csv $D/progress.json | shasum)" ] || { echo "ПРОВЕРКА ИЗМЕНИЛА ВЫГРУЗКУ"; bad=1; }
[ $bad = 0 ] && echo "ИТОГ ПРОСМОТРА: каждый чат открылся верно, выгрузка не изменилась"
exit $bad
