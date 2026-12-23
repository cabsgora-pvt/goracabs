import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../bloc/history_bloc.dart';
import '../ride_record.dart';
import 'trip_detail_page.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// Every past ride — completed, ended early, cancelled (by the rider, the
/// driver or the system), no-shows — with a status chip, newest first, and
/// All / Completed / Cancelled filters. Tapping a ride opens its details.
///
/// Also the home screen's "Rides" tab, so it keeps a no-argument constructor.
class HistoryPage extends StatelessWidget {
  static const route = '/history';
  /// Inside the home "Rides" tab: no back arrow (popping there would close
  /// home itself).
  final bool embedded;
  const HistoryPage({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => HistoryBloc()..add(LoadHistoryEvent()),
      child: Scaffold(
        appBar: blueAppBar('My rides'.tr, showBack: !embedded && Navigator.of(context).canPop()),
        backgroundColor: Cap.tile,
        body: BlocBuilder<HistoryBloc, HistoryState>(
          builder: (context, state) {
            final filter = switch (state) {
              HistoryLoaded s => s.filter,
              HistoryLoading s => s.filter,
              _ => HistoryFilter.all,
            };
            return Column(children: [
              Container(
                color: Cap.surface,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: CapSegmented(
                  key: const ValueKey('history_filter'),
                  labels: ['All'.tr, 'Completed'.tr, 'Cancelled'.tr],
                  index: filter.index,
                  onChanged: (i) => context.read<HistoryBloc>().add(SetHistoryFilterEvent(HistoryFilter.values[i])),
                ),
              ),
              Expanded(child: _body(context, state, filter)),
            ]);
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, HistoryState state, HistoryFilter filter) {
    if (state is! HistoryLoaded) return const AppLoader();
    final reload = RefreshIndicator(
      onRefresh: () async {
        final bloc = context.read<HistoryBloc>()..add(LoadHistoryEvent());
        await bloc.stream.firstWhere((s) => s is HistoryLoaded);
      },
      child: state.trips.isEmpty
          ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
              const SizedBox(height: 60),
              state.loadFailed
                  ? CapEmpty(
                      icon: Icons.wifi_off_rounded,
                      title: "Couldn't load rides — check your connection".tr,
                      action: TextButton.icon(
                        onPressed: () => context.read<HistoryBloc>().add(LoadHistoryEvent()),
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text('Retry'.tr),
                      ),
                    )
                  : CapEmpty(
                      icon: Icons.history_rounded,
                      title: switch (filter) {
                        HistoryFilter.completed => 'No completed rides yet'.tr,
                        HistoryFilter.cancelled => 'No cancelled rides'.tr,
                        HistoryFilter.all => 'No rides yet'.tr,
                      },
                      message: filter == HistoryFilter.all ? 'Your rides will show here once you take one.'.tr : null,
                    ),
            ])
          : _RideList(state: state),
    );
    return reload;
  }
}

class _RideList extends StatelessWidget {
  final HistoryLoaded state;
  const _RideList({required this.state});

  @override
  Widget build(BuildContext context) {
    final rides = state.trips;
    // One more row at the end while older rides remain: "Load more".
    final more = state.hasMore;
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: rides.length + (more ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        if (i < rides.length) return RideHistoryCard(ride: rides[i]);
        if (state.loadingMore) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.4))),
          );
        }
        return Center(
          child: TextButton.icon(
            onPressed: () => context.read<HistoryBloc>().add(LoadMoreHistoryEvent()),
            icon: Icon(state.moreFailed ? Icons.refresh : Icons.expand_more),
            label: Text(state.moreFailed ? "Couldn't load — tap to retry".tr : 'Load more rides'.tr),
          ),
        );
      },
    );
  }
}

/// The colour of a ride's status chip.
Color outcomeColor(RideOutcome o) => switch (o) {
      RideOutcome.completed => AppColors.green,
      RideOutcome.endedEarly || RideOutcome.returned || RideOutcome.noShow => AppColors.orange,
      _ => AppColors.red,
    };

IconData outcomeIcon(RideOutcome o) => switch (o) {
      RideOutcome.completed => Icons.check_circle_rounded,
      RideOutcome.endedEarly => Icons.flag_circle_rounded,
      RideOutcome.returned => Icons.assignment_return_rounded,
      RideOutcome.noShow => Icons.person_off_rounded,
      RideOutcome.stopped => Icons.stop_circle_rounded,
      _ => Icons.cancel_rounded,
    };

IconData serviceIcon(String service) => switch (service) {
      'rental' => Icons.timer_rounded,
      'outstation' => Icons.alt_route_rounded,
      'delivery' => Icons.inventory_2_rounded,
      'hire_driver' => Icons.person_pin_rounded,
      _ => Icons.local_taxi_rounded,
    };

/// One ride in the list: when, service, status chip, what the driver earned
/// (or the fare / why it was cancelled), the route and the rider.
class RideHistoryCard extends StatelessWidget {
  final RideRecord ride;
  const RideHistoryCard({super.key, required this.ride});

  @override
  Widget build(BuildContext context) {
    final r = ride;
    final outcome = r.outcome;
    final color = outcomeColor(outcome);
    // an3-1223 item 5: a cancelled ride the captain was paid for (their share
    // of the rider's cancellation fee) shows that, as earned.
    final cancelPaid = r.isCancelled && r.cancelEarning > 0;
    final earned = (r.isCompleted && r.driverEarning > 0) || cancelPaid;
    final amount = cancelPaid
        ? r.cancelEarning
        : earned ? r.driverEarning : (r.isCompleted ? r.totalFare : r.fare);
    return CapCard(
      key: ValueKey('ride_${r.id}'),
      padding: const EdgeInsets.all(14),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TripDetailPage.record(ride: r))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
            child: Icon(serviceIcon(r.service), size: 21, color: Cap.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.dateText, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text([r.serviceLabel, if (r.vehicleType.isNotEmpty) r.vehicleType].join(' · '),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(amount > 0 ? rupees(amount) : '—',
                key: ValueKey('ride_amount_${r.id}'),
                style: Cap.body(size: 16, weight: FontWeight.w900, color: r.isCancelled && !cancelPaid ? Cap.muted : null)
                    .copyWith(decoration: r.isCancelled && !cancelPaid && amount > 0 ? TextDecoration.lineThrough : null)),
            if (earned) Text('Earned'.tr, style: Cap.caption(size: 11)),
          ]),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          CapChip(r.outcomeLabel, color: color, icon: outcomeIcon(outcome), fontSize: 10.5),
          if (r.isCompleted) CapChip(r.paymentLabel, color: Cap.muted, icon: Icons.payments_outlined, fontSize: 10.5),
          if (r.earningPending) CapChip('Payment pending'.tr, color: AppColors.orange, fontSize: 10.5),
        ]),
        if (r.isCancelled && r.cancelReason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Reason: {r}'.trf({'r': r.cancelReason}),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12.5)),
        ],
        if (r.service == 'outstation' && (r.cityFrom.isNotEmpty || r.cityTo.isNotEmpty)) ...[
          const SizedBox(height: 8),
          Text('${r.cityFrom} → ${r.cityTo}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: Cap.body(size: 12.5, weight: FontWeight.w700, color: AppColors.orange)),
        ],
        if (r.pickup.isNotEmpty) ...[
          const SizedBox(height: 10),
          CapRoute(pickup: r.pickup, drop: r.drop, maxLines: 1),
        ],
        const SizedBox(height: 10),
        Container(height: 1, color: Cap.divider),
        const SizedBox(height: 8),
        Row(children: [
          CapAvatar(name: r.riderName, url: r.riderPhotoUrl, radius: 12),
          const SizedBox(width: 8),
          Expanded(
            child: Text(r.riderName, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Cap.body(size: 12.5, weight: FontWeight.w700)),
          ),
          if (r.isCompleted && r.distanceKm > 0) ...[
            Icon(Icons.route_outlined, size: 14, color: Cap.muted),
            const SizedBox(width: 3),
            Text('${r.distanceKm.toStringAsFixed(r.distanceKm == r.distanceKm.roundToDouble() ? 0 : 1)} km', style: Cap.caption(size: 12)),
          ],
          if (r.isCompleted && r.rating > 0) ...[
            const SizedBox(width: 8),
            const Icon(Icons.star_rounded, size: 15, color: Cap.amber),
            Text(r.rating.toStringAsFixed(r.rating == r.rating.roundToDouble() ? 0 : 1),
                style: Cap.body(size: 12, weight: FontWeight.w800)),
          ],
        ]),
      ]),
    );
  }
}
