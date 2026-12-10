import '../l10n/l10n.dart';

/// Minutes as a rider reads them: "45 min", "1 h", "4 h 22 min".
///
/// ETAs and trip times were printed as raw minutes everywhere, so an intercity
/// trip showed "262 min" in its ETA badge.
String formatMinutes(int minutes) {
  if (minutes < 60) return '{n} min'.trf({'n': minutes});
  final h = minutes ~/ 60, m = minutes % 60;
  return m == 0 ? '{h} h'.trf({'h': h}) : '{h} h {m} min'.trf({'h': h, 'm': m});
}

/// A time of day on the phone's clock face, as the app writes it elsewhere:
/// "9:30 AM", "4:05 PM". A server time (UTC) is shown in local time.
String clockTime(DateTime at) {
  final t = at.toLocal();
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
}
