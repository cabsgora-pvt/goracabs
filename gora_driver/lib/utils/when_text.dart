import '../l10n/l10n.dart';

/// "Today, 6:30 PM" / "Tomorrow, 12:00 AM" / "28 Nov, 9:05 AM" — the when of
/// "Scheduled for …" (scheduledLabel) on its own, in the app's language.
String scheduledWhen(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = at.hour == 0 ? 12 : (at.hour > 12 ? at.hour - 12 : at.hour);
  final time = '$h:${at.minute.toString().padLeft(2, '0')} ${at.hour >= 12 ? 'PM' : 'AM'}';
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(at.year, at.month, at.day);
  final diff = day.difference(today).inDays;
  final date = diff == 0 ? 'Today'.tr : diff == 1 ? 'Tomorrow'.tr : '${at.day} ${m[at.month - 1]}';
  return '$date, $time';
}
