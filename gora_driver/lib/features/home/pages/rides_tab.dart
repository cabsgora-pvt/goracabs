import 'package:flutter/material.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../history/pages/history_page.dart';
import '../widgets/home_overlays.dart';

/// The "Rides" tab: the bookings this driver got (the ride history page), with
/// the "Check if I can get rides" button on top.
class RidesTab extends StatelessWidget {
  final VoidCallback onCheck;
  const RidesTab({super.key, required this.onCheck});

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Cap.surface,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: RideCheckButton(onTap: onCheck),
            ),
          ),
          // The status bar is already cleared above.
          Expanded(
            child: MediaQuery.removePadding(context: context, removeTop: true, child: const HistoryPage(embedded: true)),
          ),
        ]),
      );
}
