import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The words a PDF made with package:pdf shows, in drawing order, joined by
/// spaces: each text run is read back through its font's /ToUnicode map, so
/// a test sees what a reader of the file sees (the PDF itself stores glyph
/// numbers, not text). For the app's own PDFs only — not a general parser.
String pdfText(Uint8List bytes) {
  final src = latin1.decode(bytes);
  final dicts = <int, String>{};
  final streams = <int, String>{};
  final objRe = RegExp(r'(\d+)\s+0\s+obj');
  var i = 0;
  while (i < src.length) {
    final m = objRe.allMatches(src, i).firstOrNull;
    if (m == null) break;
    final id = int.parse(m.group(1)!);
    final endObj = src.indexOf('endobj', m.end);
    if (endObj < 0) break;
    final streamAt = src.indexOf('stream', m.end);
    if (streamAt >= 0 && streamAt < endObj) {
      final dict = src.substring(m.end, streamAt);
      final len = int.parse(RegExp(r'/Length\s+(\d+)').firstMatch(dict)!.group(1)!);
      var start = streamAt + 'stream'.length;
      if (src[start] == '\r') start++;
      if (src[start] == '\n') start++;
      List<int> data = bytes.sublist(start, start + len);
      if (dict.contains('FlateDecode')) data = zlib.decode(data);
      dicts[id] = dict;
      streams[id] = latin1.decode(data);
      i = src.indexOf('endobj', start + len) + 'endobj'.length;
    } else {
      dicts[id] = src.substring(m.end, endObj);
      i = endObj + 'endobj'.length;
    }
  }

  // Font object → its glyph number → character map.
  final cmapOf = <int, Map<int, int>>{};
  dicts.forEach((id, d) {
    final tu = RegExp(r'/ToUnicode\s+(\d+)\s+0\s+R').firstMatch(d);
    final cmap = tu == null ? null : streams[int.parse(tu.group(1)!)];
    if (cmap == null) return;
    cmapOf[id] = {
      for (final e in RegExp(r'<([0-9A-Fa-f]{4})>\s*<([0-9A-Fa-f]{4,8})>').allMatches(cmap))
        int.parse(e.group(1)!, radix: 16): int.parse(e.group(2)!, radix: 16),
    };
  });
  // Resource name (/F1) → font object.
  final fontByName = <String, int>{};
  for (final d in dicts.values) {
    for (final f in RegExp(r'/Font\s*<<(.*?)>>', dotAll: true).allMatches(d)) {
      for (final r in RegExp(r'/([A-Za-z0-9_]+)\s+(\d+)\s+0\s+R').allMatches(f.group(1)!)) {
        fontByName[r.group(1)!] = int.parse(r.group(2)!);
      }
    }
  }

  final words = <String>[];
  final opRe = RegExp(r'/([A-Za-z0-9_]+)\s+[-\d.]+\s+Tf|\[<([0-9A-Fa-f]*)>\]\s*TJ');
  for (final s in streams.values) {
    if (!s.contains('TJ')) continue;
    Map<int, int> cmap = const {};
    for (final op in opRe.allMatches(s)) {
      if (op.group(1) != null) {
        cmap = cmapOf[fontByName[op.group(1)!]] ?? const {};
        continue;
      }
      final hex = op.group(2)!;
      final out = StringBuffer();
      for (var k = 0; k + 4 <= hex.length; k += 4) {
        final cp = cmap[int.parse(hex.substring(k, k + 4), radix: 16)];
        if (cp != null) out.writeCharCode(cp);
      }
      if (out.isNotEmpty) words.add(out.toString());
    }
  }
  return words.join(' ');
}

/// An Indian mobile number anywhere in [text]: ten digits starting 6–9, on
/// their own or after +91 / 0, with or without a space or dash in the middle.
final indianMobileRe = RegExp(r'(?<!\d)(?:\+?91[\s-]?|0)?[6-9]\d{4}[\s-]?\d{5}(?!\d)');
