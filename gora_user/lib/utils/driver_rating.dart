// ─────────────────────────────────────────────────────────────────────────────
// Rating the driver at the end of a ride: quick suggestions that follow the
// stars, as the driver app does for the rider (gora_driver
// features/ride/logic/rider_rating.dart). 4–5 stars offer praise, 3 stars what
// could be better, 1–2 stars what went wrong, under a heading that asks the
// matching question.
//
// The tags are English: that is what goes to the server (POST
// /rides/:id/rate {tags}); the screen shows them through `.tr`.
// ─────────────────────────────────────────────────────────────────────────────

/// 4–5 stars: what was good about the driver and the ride.
const driverPraiseTags = [
  'Polite',
  'Safe driving',
  'Clean vehicle',
  'On time',
  'Knew the route',
  'Smooth ride',
];

/// 3 stars: what could be better.
const driverNeutralTags = [
  'Could be more polite',
  'Vehicle could be cleaner',
  'Took a longer route',
  'Late for pickup',
  'Loud music',
];

/// 1–2 stars: what went wrong.
const driverIssueTags = [
  'Rude',
  'Unsafe driving',
  'Dirty vehicle',
  'Late',
  'Wrong route',
  'Asked for extra money',
  'Asked to pay outside the app',
  'Vehicle did not match the app',
];

/// The most tags one rating sends (the server keeps 8).
const kMaxRatingTags = 8;

/// The tags to offer for [stars] (none until a star is tapped).
List<String> driverRatingTags(int stars) {
  if (stars <= 0) return const [];
  if (stars <= 2) return driverIssueTags;
  if (stars == 3) return driverNeutralTags;
  return driverPraiseTags;
}

/// The heading over the tags for [stars] (English; shown through `.tr`), or
/// null before a star is tapped.
String? driverRatingQuestion(int stars) {
  if (stars <= 0) return null;
  if (stars <= 2) return 'What went wrong?';
  if (stars == 3) return 'What could be better?';
  return 'What did you like?';
}

/// The selection kept when the stars change: only tags the new stars offer.
/// A "Rude" picked at 1 star must not go to the server with a 5-star rating.
Set<String> keepDriverTagsFor(int stars, Set<String> selected) =>
    selected.where(driverRatingTags(stars).contains).toSet();

/// What is sent as `tags`: the picked tags the stars offer, in the order
/// shown, at most [kMaxRatingTags].
List<String> driverRatingTagsToSend(int stars, Iterable<String> selected) =>
    [for (final t in driverRatingTags(stars)) if (selected.contains(t)) t].take(kMaxRatingTags).toList();
