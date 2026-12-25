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
  sh('mkdir -p ' + q(dir));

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

  function save() {
    const src = source();
    if (!src) { console.log('В буфере не картинка, пропускаю'); sound('Basso', 1); return; }
    // WeChat может ещё дописывать файл: ждём, пока размер перестанет меняться
    let size = '', now = sh('stat -f %z ' + q(src));
    for (let i = 0; i < 20 && (now !== size || now === '0'); i++) {
      delay(0.2);
      size = now;
      now = sh('stat -f %z ' + q(src));
    }
    const mime = sh('file -b --mime-type ' + q(src));
    const ext = exts[mime];
    if (!ext) { console.log('Не картинка: ' + mime); sound('Basso', 1); return; }
    const md5 = sh('md5 -q ' + q(src));
    const time = sh('date "+%d.%m.%Y %H:%M:%S"');
    if (Number(sh('grep -c ' + md5 + ' ' + q(list) + ' || true')) > 0) {
      note(['-', '-', now, md5, time, 'повтор']);
      console.log('Повтор, уже сохранено');
      sound('Basso', 2);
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
