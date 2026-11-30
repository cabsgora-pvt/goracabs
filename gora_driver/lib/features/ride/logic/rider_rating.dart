// ─────────────────────────────────────────────────────────────────────────────
// Rating the rider at the end of a ride: the quick tags follow the stars.
//
// The same five praise chips ("Polite, Clean Ride, On Time…" — and "Safe
// Driving", about the driver) were offered for 1 star as for 5, so a driver
// who had a bad rider could only pick compliments. Now 4–5 stars offer praise,
// 3 stars what could be better, 1–2 stars what went wrong — under a heading
// that asks the matching question. Tags are English (they are what the server
// stores); the screens show them through `.tr`.
// ─────────────────────────────────────────────────────────────────────────────

/// 4–5 stars.
const riderPraiseTags = [
  'Polite',
  'On time at pickup',
  'Clear directions',
  'Respectful',
  'Kept the vehicle clean',
  'Easy to find',
];

/// 3 stars.
const riderNeutralTags = [
  'Kept me waiting a bit',
  'Directions were unclear',
  'Changed the route',
  'Hard to find at pickup',
  'Loud on the phone',
];

/// 1–2 stars.
const riderIssueTags = [
  'Rude',
  'Late',
  'Wrong pickup',
  'Extra stops',
  'Asked to cancel',
  'Asked to pay outside the app',
  'Unsafe behaviour',
  'Dirtied the vehicle',
];

/// The tags to offer for [stars] (0: none until a star is tapped).
List<String> riderRatingTags(int stars) {
  if (stars <= 0) return const [];
  if (stars <= 2) return riderIssueTags;
  if (stars == 3) return riderNeutralTags;
  return riderPraiseTags;
}

/// The heading over the tags for [stars] (English; shown through `.tr`).
String riderRatingQuestion(int stars) {
  if (stars <= 0) return 'Tap a star to rate the rider';
  if (stars <= 2) return 'What went wrong?';
  if (stars == 3) return 'What could be better?';
  return 'What did you like?';
}

/// The selection kept when the stars change: only tags the new stars offer.
/// A "Rude" picked at 1 star must not go to the server with a 5-star rating.
Set<String> keepTagsFor(int stars, Set<String> selected) =>
    selected.where(riderRatingTags(stars).contains).toSet();

/// What is sent as the review text: the chosen tags, then the comment.
String riderReviewText(int stars, Iterable<String> tags, [String comment = '']) {
  final offered = riderRatingTags(stars);
  final picked = [for (final t in offered) if (tags.contains(t)) t];
  return [picked.join(', '), comment.trim()].where((s) => s.isNotEmpty).join(' • ');
}
