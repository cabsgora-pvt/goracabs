// The ride code people use to point at a ride (Dec 2026): the ride id's last
// six characters, upper case. The rider app shows it as "Ride ID #A1B2C3",
// this app as "Ride code A1B2C3", and admin search finds the ride from it
// (goraadmin lib/ride-code.ts).
String rideCode(String id) {
  final t = id.trim();
  return (t.length <= 6 ? t : t.substring(t.length - 6)).toUpperCase();
}
