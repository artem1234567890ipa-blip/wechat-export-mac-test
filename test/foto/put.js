// Кладёт в буфер то же, что могла бы положить программа: put.js file|png|jpeg|tiff|text <путь или текст>
ObjC.import('AppKit');
function run(argv) {
  const pb = $.NSPasteboard.generalPasteboard, [kind, v] = argv;
  pb.clearContents;
  if (kind === 'file') return pb.writeObjects($([$.NSURL.fileURLWithPath($(v))]));
  if (kind === 'text') return pb.setStringForType($(v), $('public.utf8-plain-text'));
  if (kind === 'tiff') return pb.writeObjects($([$.NSImage.alloc.initWithContentsOfFile($(v))]));
  return pb.setDataForType($.NSData.dataWithContentsOfFile($(v)), $('public.' + kind));
}
