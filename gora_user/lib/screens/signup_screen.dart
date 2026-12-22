import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../l10n/l10n.dart';
import '../utils/app_contact.dart';
import '../widgets/ride_ui/ride_tokens.dart';
import '../providers/user_provider.dart';
import '../config/app_config.dart';
import '../services/sign_out.dart';
import 'home_screen.dart';
import 'legal_screens.dart';
import 'login_screen.dart';
import 'welcome_screen.dart';

class SignupScreen extends StatefulWidget {
  final String phone;
  /// Prefilled from the Google account after "Continue with Google".
  final String? initialName;
  final String? initialEmail;
  const SignupScreen({super.key, required this.phone, this.initialName, this.initialEmail});

  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  late final _nameController = TextEditingController(text: widget.initialName ?? '');
  final _cityController = TextEditingController();
  late final _phoneController = TextEditingController(text: widget.phone);
  late final _emailController = TextEditingController(text: widget.initialEmail ?? '');
  final _referralController = TextEditingController();
  final _cityFocusNode = FocusNode();

  // The admin's app config: the Refer & Earn switch (a friend's code is asked
  // for only while it is on).
  Map<String, dynamic>? _cfg;

  bool _loading = false;
  // Back was pressed: the session is being ended (see _backToLogin).
  bool _leaving = false;
  bool _showCityDropdown = false;
  List<String> _filteredCities = [];

  XFile? _profilePhoto;
  Uint8List? _profilePhotoBytes;
  final _picker = ImagePicker();

  static const List<String> _indianCities = [
    'Agra', 'Ahmedabad', 'Ajmer', 'Aligarh', 'Allahabad', 'Amritsar',
    'Aurangabad', 'Bangalore', 'Bareilly', 'Bhopal', 'Bhubaneswar',
    'Chandigarh', 'Chennai', 'Coimbatore', 'Dehradun', 'Delhi',
    'Dhanbad', 'Faridabad', 'Ghaziabad', 'Goa', 'Gorakhpur',
    'Gurugram', 'Guwahati', 'Gwalior', 'Hyderabad', 'Indore',
    'Jabalpur', 'Jaipur', 'Jalandhar', 'Jammu', 'Jamshedpur',
    'Jodhpur', 'Kanpur', 'Kochi', 'Kolkata', 'Kozhikode',
    'Lucknow', 'Ludhiana', 'Madurai', 'Mangalore', 'Meerut',
    'Mumbai', 'Mysore', 'Nagpur', 'Nashik', 'Navi Mumbai',
    'Noida', 'Patna', 'Pune', 'Raipur', 'Rajkot',
    'Ranchi', 'Srinagar', 'Surat', 'Thane', 'Thiruvananthapuram',
    'Tiruchirappalli', 'Udaipur', 'Vadodara', 'Varanasi', 'Vijayawada',
    'Visakhapatnam',
  ];

  @override
  void initState() {
    super.initState();
    _cfg = ApiService.cachedAppConfig;
    ApiService.getAppConfig().then((c) {
      if (mounted && c.isNotEmpty) setState(() => _cfg = c);
    }).catchError((_) {});
  }

  bool get _referralOn => referralEnabledOf(_cfg);

  /// Back — the arrow or the phone's own back. The form is opened with
  /// pushAndRemoveUntil (after the OTP, rider_sign_in.dart; from home for an
  /// account with no name yet), so it is the only route: popping it left an
  /// empty, black navigator. Instead the half-made session is ended the way
  /// Log out ends one (the server is told, then SignOutCleanup), so the next
  /// app start does not reopen this form, and the phone login opens with the
  /// welcome screen under it. A payment proof still waiting is kept: it is
  /// sent again at the next sign-in. Not while Create Account is running.
  Future<void> _backToLogin() async {
    if (_leaving || _loading) return;
    setState(() => _leaving = true);
    final nav = Navigator.of(context);
    UserProvider? users;
    try {
      users = context.read<UserProvider>();
    } catch (_) {/* no provider above this screen */}
    await ApiService.logout(timeout: const Duration(seconds: 4));
    await SignOutCleanup.run(users: users, clearPaymentProofs: false);
    if (!nav.mounted) return;
    nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const WelcomeScreen()), (route) => false);
    nav.push(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  Future<void> _captureProfilePhoto() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (picked != null) {
      final bytes = await picked.readAsBytes();
      setState(() { _profilePhoto = picked; _profilePhotoBytes = bytes; });
    }
  }

  void _onCityChanged(String value) {
    final query = value.trim().toLowerCase();
    setState(() {
      if (query.isEmpty) {
        _showCityDropdown = false;
        _filteredCities = [];
      } else {
        _filteredCities = _indianCities
            .where((c) => c.toLowerCase().contains(query))
            .toList();
        _showCityDropdown = _filteredCities.isNotEmpty;
      }
    });
  }

  void _selectCity(String city) {
    _cityController.text = city;
    setState(() {
      _showCityDropdown = false;
      _filteredCities = [];
    });
    _cityFocusNode.unfocus();
  }

  Future<void> _register() async {
    if (_leaving) return;
    if (_nameController.text.trim().isEmpty || _cityController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Name and city are required'.tr)),
      );
      return;
    }
    setState(() => _loading = true);
    try {
      // Upload profile pic first if selected
      String picUrl = '';
      if (_profilePhoto != null) {
        final fullUrl = await ApiService.uploadProfilePic(_profilePhoto!) ?? '';
        picUrl = fullUrl.replaceFirst(AppConfig.serverBaseUrl, '');
      }
      final res = await ApiService.register(
        name: _nameController.text.trim(),
        city: _cityController.text.trim(),
        email: _emailController.text.trim(),
        profilePicUrl: picUrl,
        referralCode: _referralOn ? _referralController.text : null,
      );
      if (!mounted) return;
      if (res['success'] == true) {
        if (res['user'] != null) {
          context.read<UserProvider>().setUser(res['user'] as Map<String, dynamic>);
        }
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (_) => const HomeScreen()),
          (route) => false,
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res['error'] ?? 'Registration failed'.tr)),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot connect to server'.tr)),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _cityController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _referralController.dispose();
    _cityFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The system back goes to the phone login too (see _backToLogin), never
    // to an empty navigator.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backToLogin();
      },
      child: Scaffold(
        body: Stack(
          children: [
            // Background Image
            Positioned.fill(
              child: ShaderMask(
                shaderCallback: (rect) {
                  return LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withAlpha(26),
                      Colors.black.withAlpha(102),
                      Colors.black.withAlpha(102),
                      Colors.black.withAlpha(26),
                    ],
                    stops: const [0.0, 0.3, 0.7, 1.0],
                  ).createShader(rect);
                },
                blendMode: BlendMode.dstIn,
                child: Image.asset('assets/images/login_bg.webp', fit: BoxFit.cover),
              ),
            ),

            SafeArea(
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      key: const ValueKey('signup-back'),
                      tooltip: 'Back'.tr,
                      icon: Icon(Icons.arrow_back, color: Theme.of(context).colorScheme.onSurface),
                      onPressed: _leaving ? null : _backToLogin,
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          const SizedBox(height: 8),

                          // Profile photo — camera only
                          GestureDetector(
                            onTap: _captureProfilePhoto,
                            child: Stack(
                              children: [
                                CircleAvatar(
                                  radius: 48,
                                  backgroundColor: RideUi.tile(context),
                                  backgroundImage: _profilePhotoBytes != null ? MemoryImage(_profilePhotoBytes!) : null,
                                  child: _profilePhotoBytes == null
                                      ? Icon(Icons.person, size: 40, color: RideUi.muted(context))
                                      : null,
                                ),
                                Positioned(
                                  bottom: 0, right: 0,
                                  child: Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: const BoxDecoration(
                                      color: AppTheme.primaryBlue,
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(Icons.camera_alt, size: 16, color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text('Tap to take photo'.tr,
                              style: TextStyle(fontSize: 12, color: RideUi.muted(context))),

                          const SizedBox(height: 20),

                          // White card
                          Container(
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: Theme.of(context).cardColor,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                            ),
                            padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Create Account'.tr,
                                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                                const SizedBox(height: 20),

                                _buildLabel('Full Name'.tr),
                                _buildField(controller: _nameController, hint: 'Enter your full name'.tr, icon: Icons.person_outline),
                                const SizedBox(height: 16),

                                // City with autocomplete
                                _buildLabel('City'.tr),
                                Column(
                                  children: [
                                    TextField(
                                      controller: _cityController,
                                      focusNode: _cityFocusNode,
                                      onChanged: _onCityChanged,
                                      decoration: InputDecoration(
                                        hintText: 'Type to search city'.tr,
                                        prefixIcon: const Icon(Icons.location_city_outlined),
                                        suffixIcon: _cityController.text.isNotEmpty
                                            ? IconButton(
                                                icon: const Icon(Icons.clear, size: 18),
                                                onPressed: () {
                                                  _cityController.clear();
                                                  _onCityChanged('');
                                                },
                                              )
                                            : null,
                                      ),
                                    ),
                                    if (_showCityDropdown)
                                      Container(
                                        constraints: const BoxConstraints(maxHeight: 200),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).cardColor,
                                          borderRadius: BorderRadius.circular(12),
                                          boxShadow: [BoxShadow(color: Colors.black.withAlpha(30), blurRadius: 8, offset: const Offset(0, 4))],
                                        ),
                                        child: ListView.builder(
                                          shrinkWrap: true,
                                          padding: EdgeInsets.zero,
                                          itemCount: _filteredCities.length,
                                          itemBuilder: (_, i) {
                                            final city = _filteredCities[i];
                                            return InkWell(
                                              onTap: () => _selectCity(city),
                                              child: Padding(
                                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                                child: Row(
                                                  children: [
                                                    const Icon(Icons.location_on_outlined, size: 16, color: AppTheme.primaryBlue),
                                                    const SizedBox(width: 10),
                                                    Text(city, style: const TextStyle(fontSize: 14)),
                                                  ],
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 16),

                                _buildLabel('Phone Number'.tr),
                                _buildField(controller: _phoneController, hint: 'Phone number'.tr, icon: Icons.phone_outlined, keyboardType: TextInputType.phone, showPrefix: true, readOnly: true),
                                const SizedBox(height: 16),

                                _buildLabel('Mail ID'.tr),
                                _buildField(controller: _emailController, hint: 'Enter your email'.tr, icon: Icons.email_outlined, keyboardType: TextInputType.emailAddress),

                                // A friend's Refer & Earn code — optional, and only
                                // while the admin has Refer & Earn on.
                                if (_referralOn) ...[
                                  const SizedBox(height: 16),
                                  _buildLabel('Referral code (optional)'.tr),
                                  TextField(
                                    key: const ValueKey('signup-referral'),
                                    controller: _referralController,
                                    textCapitalization: TextCapitalization.characters,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]')),
                                      LengthLimitingTextInputFormatter(16),
                                    ],
                                    decoration: InputDecoration(
                                      hintText: "Friend's code".tr,
                                      prefixIcon: const Icon(Icons.card_giftcard_outlined),
                                    ),
                                  ),
                                ],

                                const SizedBox(height: 20),

                                // The Terms and the Privacy Policy (web pages):
                                // agreed to at sign-in, restated here.
                                const LegalConsentText(key: ValueKey('signup-legal'), fontSize: 12.5),

                                const SizedBox(height: 16),

                                SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton(
                                      onPressed: _loading ? null : _register,
                                      style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                                      child: _loading
                                          ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                          : Text('Create Account'.tr),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
    );
  }

  Widget _buildField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    bool showPrefix = false,
    bool readOnly = false,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      readOnly: readOnly,
      style: TextStyle(color: readOnly ? RideUi.muted(context) : Theme.of(context).colorScheme.onSurface),
      decoration: InputDecoration(
        hintText: hint,
        filled: readOnly,
        fillColor: readOnly ? Theme.of(context).cardColor : null,
        prefixIcon: showPrefix
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('+91', style: TextStyle(color: readOnly ? RideUi.muted(context) : Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.bold, fontSize: 16)),
              )
            : Icon(icon),
        prefixIconConstraints: showPrefix ? const BoxConstraints(minWidth: 0, minHeight: 0) : null,
      ),
    );
  }
}
