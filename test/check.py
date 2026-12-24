"""Сверяет выгрузку с эталоном поддельного WeChat. Использование: check.py truth.json out_dir clicks.log"""
import difflib, json, os, re, sys

truth = json.load(open(sys.argv[1], encoding="utf-8"))
out, clicks = sys.argv[2], sys.argv[3]
bad, loose = [], []


def sq(s):
    return re.sub(r"\W", "", s.lower())


def same(a, b):
    return difflib.SequenceMatcher(None, sq(a), sq(b)).ratio()


got = []
for d in sorted(os.listdir(out + "/chats")):
    if ".part" in d or "-old-" in d:
        continue
    p = f"{out}/chats/{d}/chat.json"
    if os.path.exists(p):
        got.append((d, json.load(open(p, encoding="utf-8"))))
print("чатов в эталоне", len(truth), "выгружено", len(got))
if len(got) != len(truth):
    bad.append(f"чатов {len(got)} вместо {len(truth)}")

for t in truth:
    ids = [re.match(r"N\d+", m["text"]).group(0) for m in t["messages"] if re.match(r"N\d+", m["text"])]
    blob = lambda g: " ".join(m.get("text", "") for m in g["messages"])
    best = max(got, key=lambda g: sum(i in blob(g[1]) for i in ids), default=None)
    if not best:
        continue
    d, g = best
    text = blob(g)
    real = [m for m in t["messages"] if m["kind"] not in ("time", "system")]
    mine = [m for m in g["messages"] if m["type"] != "system"]
    lost = [i for i in ids if i not in text]
    order = [text.find(i) for i in ids if i in text]
    dup = [i for i in ids if sum(i in m.get("text", "") for m in mine) > 1]
    media = [m for m in t["messages"] if m["kind"] in ("image", "video", "gif")]
    files = [f for m in g["messages"] for f in m.get("files", [])]
    full = [f for f in files if "-chat" not in f]
    miss = [f for f in files if not os.path.exists(f"{out}/chats/{d}/{f}")]
    side = author = body = 0
    ex = sum(1 for m in mine if m.get("exact"))
    texts = sum(1 for m in real if m["kind"] == "text")
    wrong = 0
    if len(real) == len(mine):
        wrong = sum(1 for a, b in zip(real, mine) if b.get("exact") and a["text"] != b["text"])
    if len(real) == len(mine):
        for a, b in zip(real, mine):
            side += a["me"] != b["me"]
            author += (not a["me"]) and sq(a["who"]) != sq(b["author"].replace("Без имени", ""))
            body += a["kind"] == "text" and sq(a["text"]) != sq(b["text"])
    if len(real) == len(mine) and body:
        for a, b in zip(real, mine):
            if a["kind"] == "text" and sq(a["text"]) != sq(b["text"]):
                print("   было:", a["text"][:70], "| стало:", b["text"][:70].replace("\n", " / "))
    line = (f"{t['name']}: сообщений {len(mine)}/{len(real)}, потеряно меток {len(lost)}/{len(ids)}, дублей {len(dup)}, порядок {'ок' if order == sorted(order) else 'НАРУШЕН'}, "
            f"фото {len(files)}/{len(media)} (открыто {len(full)}), сторона {side}, автор {author}, неточный текст {body}, скопировано {ex}/{texts} (из них неверно {wrong}), пропусков {g['gaps']}")
    print(line)
    urls = [f"https://example.com/a/{re.search(r'N[0-9]+', m['text']).group(0)}" for m in t["messages"] if m["kind"] in ("link", "card")]
    if urls:
        have = [u for u in urls if re.search(re.escape(u) + r"(?![0-9])", text)]
        print(f"   ссылок из карточек {len(have)}/{len(urls)}")
        if len(have) != len(urls) and "--exact" in sys.argv:
            bad.append(f"{t['name']}: не все ссылки")
    # перевод, цитата, время и системные строки
    if any(m.get("when") for m in t["messages"]):
        for a, b in zip(real, mine):
            for k, j in (("quote", "quote"), ("trans", "translation")):
                if same(a[k], b.get(j, "")) < 0.85:
                    bad.append(f"{t['name']}: {j} «{a[k][:60]}» стало «{b.get(j, '')[:60]}» у {a['text'][:20]!r}")
        want_t, have_t = [m["when"] for m in t["messages"] if m["kind"] == "time"], [m["text"] for m in g["messages"] if m["type"] == "system" and m.get("time")]
        print(f"   время верно {sum(a == b for a, b in zip(want_t, have_t))}/{len(want_t)}, цитат {sum(bool(m.get('quote')) for m in mine)}/{sum(bool(m['quote']) for m in real)}, переводов {sum(bool(m.get('translation')) for m in mine)}/{sum(bool(m['trans']) for m in real)}")
        if want_t != have_t:
            bad.append(f"{t['name']}: время {[x for x in zip(want_t, have_t) if x[0] != x[1]][:5]} всего {len(have_t)}/{len(want_t)}")
        want_s, have_s = [m["text"] for m in t["messages"] if m["kind"] == "system"], [m["text"] for m in g["messages"] if m["type"] == "system" and not m.get("time")]
        for a, b in zip(want_s, have_s):
            if difflib.SequenceMatcher(None, a, b).ratio() < 0.9:
                bad.append(f"{t['name']}: системная строка «{a}» стала «{b}»")
        if len(want_s) != len(have_s):
            bad.append(f"{t['name']}: системных строк {len(have_s)}/{len(want_s)}: {have_s}")
        if difflib.SequenceMatcher(None, t["name"], g["name"]).ratio() < 0.93 or g["name"][-1] in "(（,":
            bad.append(f"имя чата «{t['name']}» стало «{g['name']}»")
    if t.get("channel"):
        if lost or dup or order != sorted(order) or g["gaps"]:
            bad.append(line)
        continue
    if not t.get("channel") and any(a["kind"] in ("image", "video", "gif") and b.get("text") for a, b in zip(real, mine)):
        bad.append(f"{t['name']}: текст с фото попал в переписку")
    if any(a["kind"] == "text" and not b.get("exact") for a, b in zip(real, mine)):
        loose.append(t["name"])
    if len(real) != len(mine) or lost or dup or order != sorted(order) or side or author or wrong or g["gaps"] or len(files) != len(media) or len(full) != len(files) or miss:
        bad.append(line)
        print("   потеряны:", lost[:10], "дубли:", dup[:5])
        print("   авторы:", [(a["who"], b["author"]) for a, b in zip(real, mine) if not a["me"] and sq(a["who"]) != sq(b["author"])][:6])

b = json.load(open(out + "/base.json", encoding="utf-8"))
kinds = {}
for v in b["chats"].values():
    kinds[v["kind"]] = kinds.get(v["kind"], 0) + 1
service = {"WeChat Pay"}
want = {"группа": sum(t["group"] for t in truth), "канал": sum(bool(t.get("channel")) and t["name"] not in service for t in truth), "служебный": sum(t["name"] in service for t in truth)}
want["личный"] = len(truth) - sum(want.values())
print("ПЕРЕПИСЬ:", {k: f"{kinds.get(k, 0)} из {n}" for k, n in want.items()}, "папок", kinds.get("папка", 0))
want["папка"] = int(any(t["name"] == "Old Group One" for t in truth))
if any(kinds.get(k, 0) != n for k, n in want.items()):
    bad.append(f"перепись не совпала: {kinds} вместо {want}")

if os.path.exists(clicks):
    bad.append("ОПАСНЫЕ НАЖАТИЯ: " + open(clicks).read().replace("\n", ", "))
if loose and "--exact" in sys.argv:
    bad.append("не все текстовые сообщения скопированы точно: " + ", ".join(loose))
rep = open(out + "/report.txt", encoding="utf-8").read()
if "сняты все чаты.\n" not in rep:
    bad.append("в отчёте нет «сняты все чаты»")
if any(t["name"] == "Olga" and t.get("dead") for t in truth) and "Показать ещё" not in rep:
    bad.append("в отчёте нет предупреждения про «Показать ещё»")
print("\nИТОГ:", "ВСЁ СОШЛОСЬ" if not bad else "ЕСТЬ ОШИБКИ\n" + "\n".join(bad))
sys.exit(bool(bad))
