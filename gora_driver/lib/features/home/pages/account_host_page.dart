import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../account/pages/account_page.dart';

/// The Account screen opened from the avatar on home (it used to be a bottom
/// tab, so the page itself has no back button: this adds one).
class AccountHostPage extends StatefulWidget {
  static const route = '/account';
  const AccountHostPage({super.key});
  @override
  State<AccountHostPage> createState() => _AccountHostPageState();
}

class _AccountHostPageState extends State<AccountHostPage> {
  @override
  void initState() {
    super.initState();
    // Rating, rides and wallet shown there come from the provider: refresh
    // them each time Account is opened, as the tab used to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        context.read<DriverProvider>().loadProfile();
      } catch (_) {/* no provider (a bare test harness) */}
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Cap.tile,
        appBar: AppBar(
          backgroundColor: Cap.tile,
          surfaceTintColor: Colors.transparent,
          foregroundColor: Cap.ink,
          elevation: 0,
          scrolledUnderElevation: 0,
          toolbarHeight: 48,
          leading: IconButton(
            key: const ValueKey('account_back'),
            tooltip: 'Back'.tr,
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.maybePop(context),
          ),
        ),
        body: const AccountPage(),
      );
}
