#!/bin/bash
# Проверка режима --look: по каждому номеру из базы открылся именно этот чат, выгрузка при этом не изменилась.
export LC_ALL=en_US.UTF-8
D=$1; B=$(cat $D/base.json $D/base.csv $D/progress.json | shasum); bad=0
./wechat_export --out $D --look-list || bad=1
while IFS=$'\t' read -r n name kind; do
  if [ "$kind" = папка ]; then
    ./wechat_export --out $D --look $n > look.log; grep "снимок" look.log
    grep -qF "Папка «${name}», снимок 1" look.log || { echo "ПРОВЕРКА НЕ ОТКРЫЛА ПАПКУ: $n $name"; tail -5 look.log; bad=1; }
    continue
  fi
  for o in "" --oldest; do
    ./wechat_export --out $D --look $n $o > look.log; grep "Снимок" look.log | tail -1
    grep -qF "чат «${name}»" look.log || { echo "ПРОВЕРКА ОТКРЫЛА НЕ ТО: $n $name $o"; tail -5 look.log; bad=1; }
  done
done < <(python3 - $D <<'P'
import csv, sys
for r in csv.reader(open(sys.argv[1] + "/base.csv", encoding="utf-8-sig"), delimiter=";"):
    if r[0] != "№":
        print(r[0] + "\t" + r[1] + "\t" + r[2])
P
)
[ "$B" = "$(cat $D/base.json $D/base.csv $D/progress.json | shasum)" ] || { echo "ПРОВЕРКА ИЗМЕНИЛА ВЫГРУЗКУ"; bad=1; }
# отдельная копия базы, в которой нет чата Olga: --redo --only должен найти его в списке и снять
python3 - $D $D-short <<'P' || bad=1
import json, os, sys
a, b = sys.argv[1:]
os.makedirs(b)
base = json.load(open(a + "/base.json")); done = json.load(open(a + "/progress.json"))
rest = lambda c: {k: v for k, v in c.items() if v.get("name") != "Olga"}
json.dump({**base, "chats": rest(base["chats"])}, open(b + "/base.json", "w"))
json.dump(rest(done), open(b + "/progress.json", "w"))
P
./wechat_export --out $D-short --mode auto --no-files --redo --only "Olga" | tail -25
python3 - $D-short <<'P' || { echo "ПРОВЕРКА: пропавший чат не вернулся"; bad=1; }
import json, sys
b = list(json.load(open(sys.argv[1] + "/base.json"))["chats"].values()); p = list(json.load(open(sys.argv[1] + "/progress.json")).values())
n = [sum(v.get("name") == "Olga" for v in x) for x in (b, p)]
assert n == [1, 1] and len(b) == 10 and len(p) == 9, (n, len(b), len(p))
P
[ $bad = 0 ] && echo "ИТОГ ПРОСМОТРА: каждый чат открылся верно, выгрузка не изменилась, пропавший чат вернулся"
exit $bad
