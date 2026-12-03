import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/driver_provider.dart';
import '../../core/constants/app_colors.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_step_scaffold.dart';
import 'widgets/reg_ui.dart';
import 'widgets/search_picker.dart';
import '../../services/driver_api_service.dart';
import 'face_capture_page.dart';
import 'registration_draft.dart';
import '../../l10n/l10n.dart';

const _indianStates = [
  'Andhra Pradesh', 'Arunachal Pradesh', 'Assam', 'Bihar', 'Chhattisgarh',
  'Goa', 'Gujarat', 'Haryana', 'Himachal Pradesh', 'Jharkhand', 'Karnataka',
  'Kerala', 'Madhya Pradesh', 'Maharashtra', 'Manipur', 'Meghalaya', 'Mizoram',
  'Nagaland', 'Odisha', 'Punjab', 'Rajasthan', 'Sikkim', 'Tamil Nadu',
  'Telangana', 'Tripura', 'Uttar Pradesh', 'Uttarakhand', 'West Bengal',
  'Delhi', 'Jammu & Kashmir', 'Ladakh', 'Puducherry', 'Chandigarh',
];

class PersonalDetailsPage extends StatefulWidget {
  static const route = '/registration/personal';
  const PersonalDetailsPage({super.key});
  @override
  State<PersonalDetailsPage> createState() => _PersonalDetailsPageState();
}

class _PersonalDetailsPageState extends State<PersonalDetailsPage> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _referralController = TextEditingController();
  String? _selectedState;
  String? _selectedGender;
  String? _selectedZoneId;
  String? _selectedZoneName;
  List<Map<String, dynamic>> _zones = [];
  bool _loading = false;
  bool _zonesLoading = true;
  late String _phone;

  // What is typed here survives the app closing mid-form (RegistrationDraft).
  late final DraftSaver _draft = DraftSaver(RegistrationDraft.personal, () => {
    'name': _name.text, 'email': _email.text, 'referral': _referralController.text,
    'state': _selectedState, 'gender': _selectedGender,
    'zoneId': _selectedZoneId, 'zoneName': _selectedZoneName,
  });

  @override
  void initState() {
    super.initState();
    RegistrationDraft.sealed = false; // filling in (again): drafts are kept
    _loadZones();
    for (final c in [_name, _email, _referralController]) {
      c.addListener(_draft.schedule);
    }
  }

  /// Fills what is still empty from the saved draft.
  Future<void> _restoreDraft() async {
    final d = await RegistrationDraft.load(RegistrationDraft.personal);
    if (!mounted || d.isEmpty) return;
    setState(() {
      RegistrationDraft.restoreInto(_name, d, 'name');
      RegistrationDraft.restoreInto(_email, d, 'email');
      RegistrationDraft.restoreInto(_referralController, d, 'referral');
      final st = (d['state'] ?? '').toLowerCase();
      _selectedState ??= _indianStates.where((x) => x.toLowerCase() == st).firstOrNull;
      final g = d['gender'];
      if (_selectedGender == null && const ['female', 'male', 'other'].contains(g)) _selectedGender = g;
      if (_selectedZoneId == null && d['zoneId'] != null) {
        final known = _zonesLoading || _zones.any((z) => (z['_id'] ?? z['id']) == d['zoneId']);
        if (known) {
          _selectedZoneId = d['zoneId'];
          _selectedZoneName = d['zoneName'];
        }
      }
    });
  }

  bool _prefilled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Once only. didChangeDependencies runs again whenever the route's status
    // changes — e.g. when the State/Zone dropdown menu closes — and re-applying
    // the prefill then reset _selectedState to the driver's old value (or null)
    // while the dropdown still showed the new choice: "Gujarat" on screen,
    // "Please select a state" on Continue.
    if (_prefilled) return;
    _prefilled = true;
    final args = ModalRoute.of(context)?.settings.arguments as Map?;
    // Pre-fill if resubmitting
    final driver = args?['driver'] as Map?;
    // A resubmission arrives without 'phone' (only the driver record), which
    // left the locked mobile field reading just "+91".
    _phone = args?['phone'] as String? ??
        (driver?['phone'] ?? '').toString();
    if (_phone.isEmpty) {
      try { _phone = Provider.of<DriverProvider>(context, listen: false).phone; } catch (_) {}
    }
    if (driver != null) {
      _name.text = driver['name'] as String? ?? '';
      _email.text = driver['email'] as String? ?? '';
      // Only values the dropdowns actually offer: a value missing from the
      // items fails Flutter's dropdown assertion, and one shown but not bound
      // is exactly the "select a state" trap.
      final st = (driver['state'] ?? '').toString().trim().toLowerCase();
      _selectedState = _indianStates.where((x) => x.toLowerCase() == st).firstOrNull;
      final g = (driver['gender'] ?? '').toString();
      _selectedGender = const ['female', 'male', 'other'].contains(g) ? g : null;
      _selectedZoneId = driver['zoneId'] as String?;
      _selectedZoneName = driver['zoneName'] as String?;
    }
    _restoreDraft();
  }

  Future<void> _loadZones() async {
    try {
      final zones = await DriverApiService.getZones();
      if (mounted) {
        setState(() {
          _zones = zones;
          _zonesLoading = false;
          // A prefilled zone that no longer exists is not a selection.
          if (_selectedZoneId != null && !zones.any((z) => (z['_id'] ?? z['id']) == _selectedZoneId)) {
            _selectedZoneId = null;
            _selectedZoneName = null;
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _zonesLoading = false);
    }
  }

  /// The state, from a searchable list of every state / union territory.
  Future<void> _pickState() async {
    final v = await showSearchPicker<String>(
      context,
      title: 'Select your state'.tr,
      searchHint: 'Search state'.tr,
      selected: _selectedState,
      options: [for (final st in _indianStates) SearchOption(value: st, label: st.tr, keywords: [st])],
    );
    if (v == null || !mounted) return;
    setState(() => _selectedState = v);
    _draft.schedule();
  }

  /// The city / zone, from the server's service zones (they decide which
  /// rides the driver gets), searchable by zone name or city.
  Future<void> _pickZone() async {
    if (_zones.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No zones available right now. Please try again later.'.tr)));
      setState(() => _zonesLoading = true);
      _loadZones();
      return;
    }
    final v = await showSearchPicker<String>(
      context,
      title: 'Where will you drive?'.tr,
      searchHint: 'Search city or zone'.tr,
      selected: _selectedZoneId,
      notListedHint: 'City not listed? Pick the zone nearest to where you will drive.'.tr,
      options: [
        for (final z in _zones)
          if (_zoneIdOf(z).isNotEmpty)
            SearchOption(
              value: _zoneIdOf(z),
              label: (z['name'] ?? '').toString(),
              subtitle: _zoneCity(z),
              keywords: [(z['city'] ?? '').toString()],
            ),
      ],
    );
    if (v == null || !mounted) return;
    final zone = _zones.firstWhere((z) => _zoneIdOf(z) == v, orElse: () => {});
    setState(() {
      _selectedZoneId = v;
      _selectedZoneName = zone['name'] as String?;
    });
    _draft.schedule();
  }

  static String _zoneIdOf(Map z) => (z['_id'] ?? z['id'] ?? '').toString();

  /// The zone's city as a second line, when it says more than the name.
  static String? _zoneCity(Map z) {
    final city = (z['city'] ?? '').toString().trim();
    final name = (z['name'] ?? '').toString().trim().toLowerCase();
    return city.isEmpty || name.contains(city.toLowerCase()) ? null : city;
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    if (_selectedState == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Please select a state'.tr)));
      return;
    }
    if (_selectedZoneId == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Please select a zone'.tr)));
      return;
    }
    setState(() => _loading = true);
    try {
      final res = await DriverApiService.savePersonal({
        'name': _name.text.trim(),
        'email': _email.text.trim(),
        'state': _selectedState,
        'zoneId': _selectedZoneId,
        'zoneName': _selectedZoneName,
        'referralCode': _referralController.text.trim().toUpperCase(),
        if (_selectedGender != null) 'gender': _selectedGender,
      });
      if (!mounted) return;
      if (res['error'] != null) {
        // 409 REGISTRATION_LOCKED: already submitted — the server's text says
        // what can no longer be changed here (zone / gender / name).
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(res['error'].toString()),
          backgroundColor: AppColors.red,
          duration: Duration(seconds: res['code'] == 'REGISTRATION_LOCKED' ? 7 : 4),
        ));
      } else {
        if (res['referralRewardOnApproval'] == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Referral code applied. Referral bonus is paid after approval.'.tr),
            backgroundColor: AppColors.green,
          ));
        }
        Navigator.pushNamed(
          context,
          FaceCapturePage.route,
          arguments: {'zoneId': _selectedZoneId, 'zoneName': _selectedZoneName},
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: {e}'.trf({'e': e})), backgroundColor: AppColors.red));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _draft.cancel();
    unawaited(_draft.flush());
    _name.dispose();
    _email.dispose();
    _referralController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RegStepScaffold(
      step: CapRegSteps.personal,
      stepLabel: 'Personal details'.tr,
      title: 'Tell us about yourself'.tr,
      subtitle: 'This is how riders and our team will know you.'.tr,
      bottom: RegCta(label: 'Continue'.tr, loading: _loading, onPressed: _submit),
      staggerChildren: false,
      children: [
        // Sections only group the fields visually: every field, validator and
        // value sent to /register/personal is unchanged.
        Form(
          key: _form,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            RegEntrance(index: RegStepScaffold.firstChildIndex, child: RegSectionCard(
              icon: Icons.person_rounded,
              color: RegPalette.blue,
              title: 'About you'.tr,
              caption: 'Your name exactly as on your licence.'.tr,
              children: [
                RegField(
                  label: 'Full name'.tr,
                  required: true,
                  child: TextFormField(
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    decoration: regInput(hint: 'As on your driving licence'.tr, icon: Icons.person_outline_rounded),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Full name is required'.tr : null,
                  ),
                ),
                RegField(
                  label: 'Mobile number'.tr,
                  child: TextFormField(
                    readOnly: true,
                    initialValue: '+91 $_phone',
                    decoration: regInput(icon: Icons.phone_iphone_rounded, iconColor: RegPalette.green,
                        suffix: Icon(Icons.lock_outline_rounded, size: 18, color: Cap.muted)),
                    style: Cap.body(size: 15, weight: FontWeight.w600, color: Cap.muted),
                  ),
                ),
                RegField(
                  label: 'Email address'.tr,
                  child: TextFormField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    decoration: regInput(hint: 'name@example.com', icon: Icons.alternate_email_rounded, iconColor: RegPalette.purple),
                    validator: (v) {
                      if (v != null && v.isNotEmpty && !v.contains('@')) return 'Enter a valid email'.tr;
                      return null;
                    },
                  ),
                ),
                // Optional and self-declared — used only so a rider who asks
                // for a female driver can actually be matched with one; never
                // shown publicly and never required to keep driving.
                RegField(
                  label: 'Gender (optional)'.tr,
                  child: DropdownButtonFormField<String>(
                    value: _selectedGender,
                    isExpanded: true,
                    decoration: regInput(hint: 'Select'.tr, icon: Icons.wc_rounded, iconColor: RegPalette.pink),
                    items: [
                      DropdownMenuItem(value: 'female', child: Text('Female'.tr)),
                      DropdownMenuItem(value: 'male', child: Text('Male'.tr)),
                      DropdownMenuItem(value: 'other', child: Text('Other'.tr)),
                    ],
                    onChanged: (v) { setState(() => _selectedGender = v); _draft.schedule(); },
                  ),
                ),
              ],
            )),
            RegEntrance(index: RegStepScaffold.firstChildIndex + 1, child: RegSectionCard(
              icon: Icons.place_rounded,
              color: RegPalette.orange,
              title: 'Where you will drive'.tr,
              caption: 'You will get rides in this city.'.tr,
              children: [
                RegField(
                  label: 'State'.tr,
                  required: true,
                  // A searchable list: type a few letters instead of
                  // scrolling through every state.
                  child: RegSearchField(
                    key: const ValueKey('reg_state_field'),
                    value: _selectedState?.tr,
                    hint: 'Select your state'.tr,
                    icon: Icons.map_outlined,
                    iconColor: RegPalette.orange,
                    onTap: _pickState,
                  ),
                ),
                RegField(
                  label: 'City / zone'.tr,
                  required: true,
                  child: RegSearchField(
                    key: const ValueKey('reg_zone_field'),
                    value: _selectedZoneName,
                    hint: 'Where will you drive?'.tr,
                    icon: Icons.location_city_rounded,
                    iconColor: RegPalette.teal,
                    loading: _zonesLoading,
                    onTap: _pickZone,
                  ),
                ),
              ],
            )),
            RegEntrance(index: RegStepScaffold.firstChildIndex + 2, child: RegSectionCard(
              icon: Icons.card_giftcard_rounded,
              color: RegPalette.green,
              title: 'Referral'.tr,
              children: [
                RegField(
                  label: 'Referral code (optional)'.tr,
                  child: TextFormField(
                    controller: _referralController,
                    textCapitalization: TextCapitalization.characters,
                    decoration: regInput(hint: "Enter a friend's code".tr, icon: Icons.redeem_rounded, iconColor: RegPalette.green),
                  ),
                ),
              ],
            )),
            // Profile photo + identity signature are captured live on the
            // next screen (camera, not a gallery picker) — that shot becomes
            // both.
            RegEntrance(index: RegStepScaffold.firstChildIndex + 3, child: _NextUpCard(
              text: "Next, you'll take a quick selfie. It becomes your profile photo and keeps your account secure.".tr,
            )),
          ]),
        ),
      ],
    );
  }
}

/// "Up next" teaser for the selfie step.
class _NextUpCard extends StatelessWidget {
  final String text;
  const _NextUpCard({required this.text});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [RegPalette.orange.withValues(alpha: 0.12), RegPalette.orange.withValues(alpha: 0.04)],
          ),
          border: Border.all(color: RegPalette.orange.withValues(alpha: 0.22)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const RegIconBadge(icon: Icons.face_retouching_natural_rounded, color: RegPalette.orange, size: 40),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: Cap.caption(size: 13, color: Cap.ink).copyWith(height: 1.4))),
        ]),
      );
}
