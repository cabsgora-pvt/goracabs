import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../config/app_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../models/models.dart';
import '../bloc/notification_bloc.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/status_banners.dart' show LoadFailedView;
import '../../history/lost_item.dart' show LostItemPage;
import '../../account/pages/documents_page.dart' show DocumentsPage;
import '../../vehicles/my_vehicles_page.dart' show MyVehiclesPage;

class NotificationPage extends StatelessWidget {
  static const route = '/notifications';
  const NotificationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => NotifBloc()..add(LoadNotifEvent()),
      child: Scaffold(
        appBar: blueAppBar('Notifications'.tr),
        backgroundColor: AppColors.cardBg,
        body: BlocBuilder<NotifBloc, NotifState>(
          builder: (context, state) {
            if (state is NotifLoading) return const AppLoader();
            if (state is NotifError) {
              return LoadFailedView(onRetry: () => context.read<NotifBloc>().add(LoadNotifEvent()));
            }
            if (state is NotifLoaded && state.items.isNotEmpty) return _NotifList(items: state.items);
            return EmptyState(message: 'No notifications'.tr, icon: Icons.notifications_off);
          },
        ),
      ),
    );
  }
}

class _NotifList extends StatelessWidget {
  final List<NotificationModel> items;
  const _NotifList({required this.items});
  @override
  Widget build(BuildContext context) => ListView.separated(
    padding: const EdgeInsets.all(16),
    itemCount: items.length,
    separatorBuilder: (_, __) => const SizedBox(height: 8),
    itemBuilder: (_, i) => _NotifCard(notif: items[i]),
  );
}

class _NotifCard extends StatelessWidget {
  final NotificationModel notif;
  const _NotifCard({required this.notif});

  /// A rider's lost item report: opens the report to answer it.
  bool get _lostItem => notif.source == 'lost_item' && notif.rideId.isNotEmpty;

  /// A document expiry reminder or a renewal approved / not accepted
  /// (lib/doc-expiry, lib/doc-renewal): opens Documents, like the push does.
  bool get _docs => notif.source == 'doc_expiry';

  /// 1.7.9: a vehicle the captain added was approved / not approved
  /// (goraadmin lib/vehicle-review): opens My vehicles, like the push does.
  bool get _vehicles => notif.source == 'vehicle_review';

  bool get _opens => _lostItem || _docs || _vehicles;

  Color get _typeColor {
    if (_lostItem) return AppColors.orange;
    if (_docs) return AppColors.red;
    if (_vehicles) return Cap.accent;
    switch (notif.type) {
      case 'ride': return Cap.accent;
      case 'payment': return AppColors.green;
      case 'incentive': return AppColors.orange;
      case 'document': return AppColors.red;
      // The admin changed the Captain Pass / commission modes.
      case 'plan_rules': return AppColors.orange;
      default: return AppColors.accent;
    }
  }

  IconData get _typeIcon {
    if (_lostItem) return Icons.luggage_rounded;
    if (_docs) return Icons.folder;
    if (_vehicles) return Icons.directions_car_rounded;
    switch (notif.type) {
      case 'ride': return Icons.directions_car;
      case 'payment': return Icons.payment;
      case 'incentive': return Icons.celebration;
      case 'document': return Icons.folder;
      case 'plan_rules': return Icons.workspace_premium_rounded;
      default: return Icons.notifications;
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = _card();
    if (!_opens) return card;
    return GestureDetector(
      key: ValueKey(_lostItem
          ? 'notif_lost_item_${notif.id}'
          : _vehicles
              ? 'notif_vehicles_${notif.id}'
              : 'notif_docs_${notif.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _lostItem
          ? Navigator.of(context).push(LostItemPage.route(notif.rideId))
          : Navigator.of(context).pushNamed(_vehicles ? MyVehiclesPage.route : DocumentsPage.route),
      child: card,
    );
  }

  Widget _card() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: notif.isRead ? AppColors.white : Cap.accent.withValues(alpha: AppColors.dark ? 0.12 : 0.04),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: notif.isRead ? Colors.transparent : Cap.accent.withValues(alpha: 0.25)),
      boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 6)],
    ),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: _typeColor.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
        child: Icon(_typeIcon, color: _typeColor, size: 20),
      ),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(notif.title, style: TextStyle(fontWeight: notif.isRead ? FontWeight.w600 : FontWeight.w800, fontSize: 13, color: AppColors.textDark)),
        const SizedBox(height: 3),
        Text(notif.body, style: TextStyle(fontSize: 12, color: AppColors.textGrey, height: 1.4), maxLines: 2, overflow: TextOverflow.ellipsis),
        if (notif.imageUrl.trim().isNotEmpty) _NotifImage(url: AppConfig.imageUrl(notif.imageUrl.trim())),
        const SizedBox(height: 4),
        Text(notif.time, style: TextStyle(fontSize: 10, color: AppColors.textGrey)),
      ])),
      if (!notif.isRead)
        Container(width: 8, height: 8, decoration: BoxDecoration(color: Cap.accent, shape: BoxShape.circle)),
      if (_opens) Icon(Icons.chevron_right_rounded, color: AppColors.textGrey),
    ]),
  );
}

/// The notification's picture under its text. A broken link hides it.
class _NotifImage extends StatelessWidget {
  final String url;
  const _NotifImage({required this.url});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 180),
        child: Image.network(
          url,
          key: const ValueKey('notif_image'),
          width: double.infinity,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      ),
    ),
  );
}
