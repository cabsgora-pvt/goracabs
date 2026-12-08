/// The admin's Captain Pass / commission modes (GET /auth/driver/profile →
/// `planRules: {captainPass, commission}`; also inside `driver`). At least one
/// is always on; an older server sends nothing, which means both on — the
/// behaviour before the modes existed.
///
///   pass ON,  commission OFF (A) → only drivers with an active pass go online
///   pass ON,  commission ON  (B) → everyone; nothing changes
///   pass OFF, commission ON  (C) → everyone; a pass no longer counts (its
///                                  holders pay the normal commission) and no
///                                  pass can be bought
class PlanRules {
  final bool captainPass;
  final bool commission;
  const PlanRules({this.captainPass = true, this.commission = true});

  static const both = PlanRules();

  /// From a `planRules` value; anything that is not a map is "both on".
  factory PlanRules.fromJson(Object? v) {
    if (v is! Map) return both;
    final pass = v['captainPass'] != false;
    final comm = v['commission'] != false;
    // Never both off (the server cleans it the same way).
    if (!pass && !comm) return both;
    return PlanRules(captainPass: pass, commission: comm);
  }

  /// From a profile reply ({driver, planRules}) or a driver map.
  factory PlanRules.fromProfile(Map<String, dynamic>? res) {
    if (res == null) return both;
    final top = res['planRules'];
    if (top is Map) return PlanRules.fromJson(top);
    final d = res['driver'];
    if (d is Map) return PlanRules.fromJson(d['planRules']);
    return both;
  }

  /// Mode A: a pass is the only way to go online.
  bool get passRequired => captainPass && !commission;

  /// Mode C: passes are switched off by Gora.
  bool get passOff => !captainPass;

  @override
  bool operator ==(Object other) => other is PlanRules && other.captainPass == captainPass && other.commission == commission;
  @override
  int get hashCode => Object.hash(captainPass, commission);
  @override
  String toString() => 'PlanRules(pass: $captainPass, commission: $commission)';
}

/// What a driver is told about the modes.
enum PlanNotice {
  /// Nothing special (mode B, or nothing that affects this driver).
  none,

  /// Mode A and no active pass: "Captain Pass needed to go online".
  passNeeded,

  /// Mode C and an active pass: it is paused, commission is counted.
  passPaused,
}

PlanNotice planNoticeFor(PlanRules rules, {required bool passActive}) {
  if (rules.passRequired) return passActive ? PlanNotice.none : PlanNotice.passNeeded;
  if (rules.passOff) return passActive ? PlanNotice.passPaused : PlanNotice.none;
  return PlanNotice.none;
}

/// Whether the profile's driver has a pass running right now in their city
/// (the server's hasActiveSubscription && passValidIn: active, not past its
/// expiry, and bought in the city they are in — a pass with no city, or a
/// driver with none, counts anywhere).
bool passActiveIn(Map<String, dynamic>? driver, [DateTime? now]) {
  if (driver == null || driver['subscriptionActive'] != true) return false;
  final exp = DateTime.tryParse('${driver['subscriptionExpiresAt'] ?? ''}');
  if (exp == null || !exp.isAfter(now ?? DateTime.now())) return false;
  final own = (driver['subscriptionZoneId'] ?? '').toString();
  final here = (driver['zoneId'] ?? '').toString();
  return own.isEmpty || here.isEmpty || own == here;
}
