import 'package:flutter/widgets.dart';

/// The smallest and largest text scale the app follows from the phone's
/// font-size setting. Below 1.0 nothing is gained; above 1.3 fixed-height
/// parts (the 56 px OTP boxes, ride buttons, the home sheet) overflow.
const double kMinTextScale = 1.0;
const double kMaxTextScale = 1.3;

/// [scaler] held between [kMinTextScale] and [kMaxTextScale].
TextScaler appTextScaler(TextScaler scaler) =>
    scaler.clamp(minScaleFactor: kMinTextScale, maxScaleFactor: kMaxTextScale);

/// Applies [appTextScaler] to everything below it (the whole app: see the
/// MaterialApp builder in main.dart).
class AppTextScale extends StatelessWidget {
  final Widget child;
  const AppTextScale({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final scaler = appTextScaler(mq.textScaler);
    if (scaler == mq.textScaler) return child;
    return MediaQuery(data: mq.copyWith(textScaler: scaler), child: child);
  }
}
