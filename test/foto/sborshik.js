ObjC.import('AppKit');

function run(argv) {
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  const q = s => "'" + String(s).replace(/'/g, "'\\''") + "'";
  const sh = c => app.doShellScript(c);
  const fm = $.NSFileManager.defaultManager;
  const exists = p => fm.fileExistsAtPath($(p));

  const chat = (argv[0] || '').trim().replace(/[\/:]/g, '_');
  if (!chat) return 'Укажи название чата в кавычках';
  const root = $.NSHomeDirectory().js + '/wechat-foto';
  const dir = root + '/' + chat;
  const list = dir + '/spisok.tsv';
  const stop = root + '/STOP';
  const tmp = $.NSTemporaryDirectory().js + 'wechat-foto-tmp';
  const files = dir + '/fayly';
  const voice = argv[1] === 'golos';
  sh('mkdir -p ' + q(files));

  // Останавливает только STOP, созданный или обновлённый после запуска
  const started = Date.now() / 1000;
  const stopped = () => {
    if (!exists(stop)) return false;
    const a = fm.attributesOfItemAtPathError($(stop), null);
    return Number(a.objectForKey($('NSFileModificationDate')).timeIntervalSince1970) > started;
  };

  const sound = (name, times) => {
    const one = 'afplay /System/Library/Sounds/' + name + '.aiff';
    sh('(' + Array(times).fill(one).join('; ') + ') > /dev/null 2>&1 &');
  };
  const note = cells => sh('printf "%s\\n" ' + q(cells.join('\t')) + ' >> ' + q(list));
  if (!exists(list)) note(['файл', 'размер', 'байт', 'md5', 'время сохранения', 'итог']);

  const pad = n => String(n).padStart(3, '0');
  let n = Number(sh('ls ' + q(dir) + " | sed -nE 's/^0*([0-9]+)\\.[a-z]+$/\\1/p' | sort -n | tail -1") || 0);
  const exts = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/gif': 'gif', 'image/webp': 'webp', 'image/heic': 'heic', 'image/tiff': 'tiff', 'image/bmp': 'bmp', 'image/x-ms-bmp': 'bmp' };
  const pb = $.NSPasteboard.generalPasteboard;

  function source() {
    const s = pb.stringForType($('public.file-url'));
    if (!s.isNil()) {
      const u = $.NSURL.URLWithString(s);
      if (!u.isNil() && !u.path.isNil() && exists(u.path.js)) return u.path.js;
    }
    for (const t of ['public.jpeg', 'public.png', 'com.compuserve.gif', 'public.tiff']) {
      const d = pb.dataForType($(t));
      if (!d.isNil() && d.writeToFileAtomically($(tmp), true)) return tmp;
    }
    return null;
  }

  function saveVoice() {
    const s = pb.stringForType($('public.utf8-plain-text'));
    if (s.isNil() || !s.js.trim()) { console.log('В буфере нет текста'); sound('Basso', 1); return; }
    sh('printf "%s\\n\\n" ' + q(s.js.trim()) + ' >> ' + q(dir + '/golosovye.txt'));
    console.log('Текст голосового записан');
    sound('Tink', 1);
  }

  // Видео и документы сохраняются под своим именем, у тёзок появляется номер
  function fileName(src) {
    const base = src.split('/').pop(), dot = base.lastIndexOf('.');
    const stem = dot > 0 ? base.slice(0, dot) : base, tail = dot > 0 ? base.slice(dot) : '';
    let name = base;
    for (let i = 2; exists(files + '/' + name); i++) name = stem + ' (' + i + ')' + tail;
    return name;
  }

  function save() {
    if (voice) return saveVoice();
    const src = source();
    if (!src) { console.log('В буфере нет ни фото, ни файла'); sound('Basso', 1); return; }
    if (sh('test -d ' + q(src) + ' && echo 1 || true')) { console.log('Это папка, пропускаю'); sound('Basso', 1); return; }
    // WeChat может ещё дописывать файл: ждём, пока размер перестанет меняться
    let size = '', now = sh('stat -f %z ' + q(src));
    for (let i = 0; now === '0' ? i < 10 : i < 100 && now !== size; i++) {
      delay(0.2);
      size = now;
      now = sh('stat -f %z ' + q(src));
    }
    if (now === '0' || now !== size) { console.log('Файл пустой или ещё скачивается, скопируй его позже'); sound('Basso', 1); return; }
    const mime = sh('file -b --mime-type ' + q(src));
    const ext = exts[mime];
    if (!ext && /\.dat$/i.test(src)) { console.log('Служебный файл WeChat, не фото: ' + src); sound('Basso', 1); return; }
    const md5 = sh('md5 -q ' + q(src));
    const time = sh('date "+%d.%m.%Y %H:%M:%S"');
    if (Number(sh('grep -c ' + md5 + ' ' + q(list) + ' || true')) > 0) {
      note(['-', '-', now, md5, time, 'повтор']);
      console.log('Повтор, уже сохранено');
      sound('Basso', 2);
      return;
    }
    if (!ext) {
      const name = fileName(src);
      sh('cp -n ' + q(src) + ' ' + q(files + '/' + name));
      note(['fayly/' + name, '-', now, md5, time, 'сохранено']);
      console.log('Файл: ' + name);
      sound('Tink', 1);
      return;
    }
    const name = pad(n + 1) + '.' + ext;
    sh('cp -n ' + q(src) + ' ' + q(dir + '/' + name));
    n += 1;
    const px = sh('sips -g pixelWidth -g pixelHeight ' + q(dir + '/' + name) + " | awk '/pixel/{print $2}' | paste -sd x -");
    note([name, px, now, md5, time, 'сохранено']);
    console.log(name + '  ' + px);
    sound('Tink', 1);
  }

  let last = String(pb.changeCount);
  console.log('Сборщик работает: ' + chat + ', следующий номер ' + pad(n + 1));
  while (!stopped()) {
    delay(0.2);
    const c = String(pb.changeCount);
    if (c === last) continue;
    last = c;
    delay(0.3);
    try { save(); } catch (e) { console.log('Ошибка: ' + e); sound('Basso', 1); }
  }
  return 'Остановлен. Последний номер: ' + pad(n);
}
