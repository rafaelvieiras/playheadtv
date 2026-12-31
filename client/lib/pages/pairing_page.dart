// Connect-this-device screen. It offers two ways to get a device token from
// the backend:
//
//   * Sign in: POST /pair/credentials with the app_user e-mail/password. One
//     step, no PIN; the default where typing is easy (web, desktop, phone).
//   * Pairing code: POST /pair, show the temporary PIN and a QR of
//     <server>/pin?code=<PIN>, then poll /pair/poll. The default on a TV.
//
// On success either path hands back the device token and Jellyfin URL/key;
// they are stored through the existing connection store and the app moves to
// the home page. "Select another server" goes to ServerUrlPage; "Enter details
// manually" keeps the old SetupPage reachable. Six baseline buttons only,
// UiScale for every size, and no secret (password, PIN, poll secret, token or
// API key) is ever logged.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';

import '../config/connection_settings.dart';
import '../input/input_action.dart';
import '../log/log.dart';
import '../main.dart' show AppConfig;
import '../services/device_identity.dart';
import '../services/pairing_boot.dart' show ServerUrlResolver;
import '../services/pairing_service.dart';
import '../services/settings_service.dart';
import '../ui/first_run_metrics.dart';
import '../ui/form_factor.dart';
import '../ui/ui_scale.dart';
import '../widgets/first_run_action.dart';
import '../widgets/focus_reveal.dart';
import '../widgets/web_credentials_form.dart';
import 'mosaic_page.dart';
import 'server_url_page.dart';
import 'setup_page.dart';
import 'settings_common.dart';

/// The two connection methods offered by the first-run screen.
enum ConnectMode { credentials, code }

/// The default method: a television remote is poor at e-mail/password, so it
/// starts on the pairing code; every other client starts on Sign in.
ConnectMode defaultConnectMode({required bool isTelevision}) =>
    isTelevision ? ConnectMode.code : ConnectMode.credentials;

/// Called after the credentials are stored, with the page's own context. The
/// boot flow in main.dart replaces itself with the home page here.
typedef PairingDone = void Function(BuildContext context);

class PairingPage extends StatefulWidget {
  /// The normalised backend URL the pairing talks to.
  final String serverUrl;
  final PairingDone? onDone;

  /// Replaced by tests (the API client uses it).
  final http.Client? httpClient;

  /// Forces the starting method; null uses [defaultConnectMode]. Tests use it
  /// to cover both branches deterministically.
  final ConnectMode? initialMode;

  const PairingPage({
    super.key,
    required this.serverUrl,
    this.onDone,
    this.httpClient,
    this.initialMode,
  });

  @override
  State<PairingPage> createState() => _PairingPageState();
}

class _PairingPageState extends State<PairingPage> {
  SettingsService? _settings;
  KeyBindingsService? _keyBindings;
  PairingApi? _api;
  Timer? _timer;

  late final ConnectMode _initialMode;
  late ConnectMode _mode;
  late String _serverUrl;
  String? _pin;
  String? _pollSecret;
  Duration _pollInterval = const Duration(seconds: 3);

  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _jellyfinUrlController = TextEditingController();
  final _jellyfinKeyController = TextEditingController();
  final _webCredentials = WebCredentialsFormController();
  bool _signingIn = false;
  bool _needsJellyfin = false;

  // Flutter web leaves semantics off until the accessibility placeholder is
  // activated. The first-run screens are small, so keep semantics on while
  // this page is visible: screen readers see the fields and buttons at once.
  SemanticsHandle? _semanticsHandle;

  // Bumped on every restart/dispose so a late response from an old PIN can
  // never overwrite a newer one.
  int _generation = 0;
  bool _loading = true;
  bool _approved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
    _serverUrl = ServerUrlResolver.normalize(widget.serverUrl);
    _initialMode = widget.initialMode ?? defaultConnectMode(isTelevision: DeviceIdentity.isTelevision);
    _mode = _initialMode;
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final settings = await SettingsService.create();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _keyBindings = KeyBindingsService(settings);
      _loading = _mode == ConnectMode.code;
    });
    _api = PairingApi(baseUrl: _serverUrl, client: widget.httpClient);
    if (_mode == ConnectMode.code) await _startPairing();
  }

  void _selectMode(ConnectMode mode) {
    if (_mode == mode) return;
    if (_mode == ConnectMode.code) {
      _timer?.cancel();
      _generation++;
      _pin = null;
      _pollSecret = null;
    }
    setState(() {
      _mode = mode;
      _error = null;
      _loading = mode == ConnectMode.code;
    });
    if (mode == ConnectMode.code) unawaited(_startPairing());
  }

  Future<void> _startPairing() async {
    final api = _api;
    if (api == null || _mode != ConnectMode.code) return;
    _timer?.cancel();
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _pin = null;
      _pollSecret = null;
    });
    final device = await DeviceIdentity.detect();
    final result = await api.start(
      name: DeviceIdentity.name(hostname: device.model),
      platform: DeviceIdentity.platform(isAndroidTv: device.isTv),
    );
    if (!mounted || generation != _generation || _mode != ConnectMode.code) return;
    switch (result) {
      case final PairingStarted started:
        setState(() {
          _loading = false;
          _pin = started.pin;
          _pollSecret = started.pollSecret;
          _pollInterval = started.pollInterval;
        });
        // The PIN itself is never logged.
        Log.info('pairing', 'pairing code issued, expires in ${started.expiresIn.inSeconds}s');
        _schedulePoll(started.pollInterval);
      case final PairingStartFailure failure:
        setState(() {
          _loading = false;
          _error = failure.message;
        });
        Log.info('pairing', 'pairing start refused (${failure.statusCode ?? 'network'})');
    }
  }

  void _schedulePoll(Duration interval) {
    _timer?.cancel();
    _timer = Timer(interval, () => unawaited(_poll()));
  }

  Future<void> _poll() async {
    final api = _api;
    final secret = _pollSecret;
    if (api == null || secret == null || _mode != ConnectMode.code) return;
    final generation = _generation;
    final result = await api.poll(secret, retryAfter: _pollInterval);
    if (!mounted || generation != _generation || _mode != ConnectMode.code) return;
    switch (result) {
      case PairingPending(:final retryAfter):
        _pollInterval = retryAfter;
        _schedulePoll(retryAfter);
      case final PairingApproved approved:
        await _onApproved(approved);
      case PairingExpired():
        Log.info('pairing', 'pairing code expired, requesting a new one');
        await _startPairing();
      case final PairingPollFailure failure:
        // A transport hiccup, not an expiry: keep the PIN and poll again.
        Log.info('pairing', 'pairing poll failed (${failure.statusCode ?? 'network'})');
        _schedulePoll(_pollInterval);
    }
  }

  Future<void> _signIn() async {
    final api = _api;
    if (api == null || _signingIn || _approved) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Enter your e-mail and password.');
      return;
    }
    setState(() {
      _signingIn = true;
      _error = null;
    });
    final device = await DeviceIdentity.detect();
    final result = await api.signIn(
      email: email,
      password: password,
      name: DeviceIdentity.name(hostname: device.model),
      platform: DeviceIdentity.platform(isAndroidTv: device.isTv),
      jellyfinUrl: _needsJellyfin ? _jellyfinUrlController.text.trim() : '',
      jellyfinApiKey: _needsJellyfin ? _jellyfinKeyController.text : '',
    );
    if (!mounted) return;
    switch (result) {
      case final PairingApproved approved:
        await _onApproved(approved);
      case final PairingPollFailure failure:
        setState(() {
          _signingIn = false;
          if (failure.statusCode == 422) {
            _needsJellyfin = true;
            _error = 'This server has no media server configured yet. Enter the Jellyfin URL and API key.';
          } else {
            _error = failure.message;
          }
        });
        Log.info('pairing', 'sign-in refused (${failure.statusCode ?? 'network'})');
      default:
        setState(() {
          _signingIn = false;
          _error = 'The server sent an unexpected response.';
        });
    }
  }

  Future<void> _onApproved(PairingApproved approved) async {
    final settings = _settings;
    if (settings == null || _approved) return;
    _approved = true;
    _timer?.cancel();
    setState(() {
      _loading = true;
      _signingIn = false;
    });
    final connection = ConnectionSettings(
      jellyfinUrl: approved.jellyfinUrl,
      jellyfinApiKey: approved.jellyfinApiKey,
      playheadBaseUrl: _serverUrl,
      playheadDeviceToken: approved.deviceToken,
    ).normalized();
    final problem = connection.validate();
    if (problem != null) {
      _approved = false;
      // The PIN is dropped so the error screen (with "Try again") shows; the
      // server's reply cannot be used, so the old code is of no value anyway.
      setState(() {
        _loading = false;
        _signingIn = false;
        if (_mode == ConnectMode.code) {
          _pin = null;
          _pollSecret = null;
        }
        _error = problem;
      });
      return;
    }
    await settings.setConnection(connection);
    await settings.setChosenServerUrl(_serverUrl);
    AppConfig.applyStoredConnection(connection);
    if (!kIsWeb && _mode == ConnectMode.credentials) {
      // Let the platform password manager offer to save the sign-in.
      TextInput.finishAutofillContext(shouldSave: true);
    }
    // No token, password or key is logged.
    Log.info('pairing', _mode == ConnectMode.code ? 'device approved, connection stored' : 'signed in, connection stored');
    if (!mounted) return;
    final onDone = widget.onDone;
    if (onDone != null) {
      onDone(context);
      return;
    }
    // Stand-in for the home page until main.dart wires this page in: the same
    // destination the current first-run setup flow uses.
    Navigator.of(context)
        .pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const MosaicPage()), (route) => false);
  }

  // Secondary screens are pushed, not swapped in: Back from either one returns
  // to this screen.
  void _resume() {
    if (_mode != ConnectMode.code) return;
    if (_pin != null && _pollSecret != null) {
      // The code is still valid (a stale one answers 404 and gets replaced).
      _schedulePoll(_pollInterval);
    } else {
      unawaited(_startPairing());
    }
  }

  Future<void> _goToServerUrl() async {
    _timer?.cancel();
    final chosen = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => ServerUrlPage(httpClient: widget.httpClient, returnsResult: true),
    ));
    if (!mounted || _approved) return;
    if (chosen != null && chosen != _serverUrl) {
      _api?.close();
      _serverUrl = chosen;
      _api = PairingApi(baseUrl: _serverUrl, client: widget.httpClient);
      if (_mode == ConnectMode.code) {
        await _startPairing();
      } else {
        setState(() => _error = null);
      }
      return;
    }
    _resume();
  }

  Future<void> _goToManual() async {
    _timer?.cancel();
    await Navigator.of(context).push<void>(MaterialPageRoute(
      // Not the first screen any more: it sits above this page, so Back returns.
      builder: (_) => SetupPage(
        httpClient: widget.httpClient,
        onSaved: (ctx) => Navigator.of(ctx)
            .pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const MosaicPage()), (route) => false),
      ),
    ));
    // Saved: the whole stack (this page included) was replaced.
    if (!mounted || _approved || AppConfig.isConnectionConfigured) return;
    _resume();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _generation++;
    _api?.close();
    _semanticsHandle?.dispose();
    _semanticsHandle = null;
    _emailController.dispose();
    _passwordController.dispose();
    _jellyfinUrlController.dispose();
    _jellyfinKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (context.formFactor == ClientFormFactor.tv) {
      return _buildPage(context);
    }
    return UiScaled(child: _buildPage(context));
  }

  Widget _modeSelector(BuildContext context) {
    Widget modeButton(String key, ConnectMode mode, String label) {
      final selected = _mode == mode;
      final scheme = Theme.of(context).colorScheme;
      return Semantics(
        button: true,
        selected: selected,
        focusable: true,
        enabled: _settings != null,
        label: label,
        onTap: _settings == null ? null : () => _selectMode(mode),
        child: ExcludeSemantics(
          child: OutlinedButton(
            key: Key(key),
            onPressed: _settings == null ? null : () => _selectMode(mode),
            style: OutlinedButton.styleFrom(
              backgroundColor: selected ? scheme.primaryContainer : null,
              foregroundColor: selected ? scheme.onPrimaryContainer : null,
              minimumSize: Size(0, FirstRunMetrics.of(context.formFactor).minActionHeight),
            ),
            child: Padding(
              padding: EdgeInsets.all(context.ui(10)),
              child: Text(label, style: TextStyle(fontSize: context.ui(20))),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
      child: Row(
        children: [
          Expanded(child: modeButton('pairing-mode-credentials', ConnectMode.credentials, 'Sign in')),
          SizedBox(width: context.ui(12)),
          Expanded(child: modeButton('pairing-mode-code', ConnectMode.code, 'Pairing code')),
        ],
      ),
    );
  }

  Widget _textField(
    BuildContext context,
    String key,
    TextEditingController controller,
    String label, {
    bool obscureText = false,
    bool autofocus = false,
    bool last = false,
    TextInputType? keyboardType,
    Iterable<String>? autofillHints,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(6)),
      child: TextField(
        key: Key(key),
        controller: controller,
        autofocus: autofocus,
        obscureText: obscureText,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: keyboardType,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        autofillHints: autofillHints,
        style: TextStyle(fontSize: context.ui(22)),
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          labelStyle: TextStyle(fontSize: context.ui(20)),
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => last ? unawaited(_signIn()) : FocusScope.of(context).nextFocus(),
      ),
    );
  }

  Widget _credentialsFields(BuildContext context) {
    if (kIsWeb) {
      final scheme = Theme.of(context).colorScheme;
      return WebCredentialsForm(
        key: const Key('pairing-credentials-form'),
        controller: _webCredentials,
        emailController: _emailController,
        passwordController: _passwordController,
        enabled: _settings != null && !_signingIn,
        autofocus: true,
        onSubmit: () => unawaited(_signIn()),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(6)),
        fieldHeight: math.max(44, context.ui(64)),
        gap: context.ui(12),
        fontSize: context.ui(22),
        labelFontSize: math.max(11, context.ui(15)),
        background: Theme.of(context).scaffoldBackgroundColor,
        textColor: scheme.onSurface,
        labelColor: scheme.onSurfaceVariant,
        outlineColor: scheme.outline,
        accentColor: scheme.primary,
      );
    }
    return AutofillGroup(
      child: Column(
        children: [
          _textField(
            context,
            'pairing-email-field',
            _emailController,
            'E-mail',
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
          ),
          _textField(
            context,
            'pairing-password-field',
            _passwordController,
            'Password',
            obscureText: true,
            last: !_needsJellyfin,
            autofillHints: const [AutofillHints.password],
          ),
        ],
      ),
    );
  }

  Widget _credentialsBody(BuildContext context) {
    final connect = FilledButton(
      key: const Key('pairing-sign-in-button'),
      onPressed: _signingIn
          ? null
          : () {
              if (kIsWeb && _webCredentials.submit()) return;
              unawaited(_signIn());
            },
      child: Padding(
        padding: EdgeInsets.all(context.ui(10)),
        child: Text('Connect', style: TextStyle(fontSize: context.ui(20))),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
          child: Text(
            'Sign in with your Playhead TV account to connect this device.',
            style: TextStyle(fontSize: context.ui(20)),
          ),
        ),
        _credentialsFields(context),
        if (_needsJellyfin) ...[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(6)),
            child: Text(
              'This server has no media server configured yet. Enter the Jellyfin address and API key.',
              key: const Key('pairing-jellyfin-help'),
              style: TextStyle(fontSize: context.ui(20)),
            ),
          ),
          _textField(
            context,
            'pairing-jellyfin-url-field',
            _jellyfinUrlController,
            'Jellyfin URL',
            keyboardType: TextInputType.url,
          ),
          _textField(
            context,
            'pairing-jellyfin-key-field',
            _jellyfinKeyController,
            'Jellyfin API key',
            obscureText: true,
            last: true,
          ),
        ],
        if (_error != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
            child: Semantics(
              liveRegion: true,
              container: true,
              label: _error!,
              child: ExcludeSemantics(
                child: Text(
                  _error!,
                  key: const Key('pairing-error'),
                  style: TextStyle(fontSize: context.ui(20), color: Colors.redAccent),
                ),
              ),
            ),
          ),
        if (_signingIn)
          Padding(
            padding: EdgeInsets.all(context.ui(12)),
            child: Semantics(
              label: 'Signing in',
              child: const ExcludeSemantics(child: Center(child: CircularProgressIndicator())),
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
          child: FirstRunMetrics.of(context.formFactor).fullWidthActions
              ? FirstRunAction(child: connect)
              : Align(alignment: Alignment.centerLeft, child: connect),
        ),
      ],
    );
  }

  Widget _qr(BuildContext context) {
    final pin = _pin;
    if (pin == null) return const SizedBox.shrink();
    final data = '$_serverUrl/pin?code=${Uri.encodeQueryComponent(pin)}';
    return Center(
      child: Semantics(
        image: true,
        label: 'QR code for approving this device',
        child: ExcludeSemantics(
          child: Container(
            key: const Key('pairing-qr'),
            margin: EdgeInsets.symmetric(vertical: context.ui(12)),
            // White background plus padding gives the QR its required quiet zone.
            padding: EdgeInsets.all(context.ui(16)),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(context.ui(12))),
            child: QrImageView(
              // The encoded address is also the key, so a test can read what the QR holds.
              key: ValueKey<String>('pairing-qr-data:$data'),
              data: data,
              version: QrVersions.auto,
              size: context.ui(200),
              errorCorrectionLevel: QrErrorCorrectLevel.M,
            ),
          ),
        ),
      ),
    );
  }

  Widget _codeBody(BuildContext context) {
    final pin = _pin;
    if (pin == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
            child: Text(_error ?? 'The server did not offer a pairing code.',
                key: const Key('pairing-error'),
                style: TextStyle(fontSize: context.ui(20), color: Colors.redAccent)),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(6)),
            child: OutlinedButton(
              key: const Key('pairing-retry-button'),
              onPressed: () => unawaited(_startPairing()),
              child: Padding(
                padding: EdgeInsets.all(context.ui(10)),
                child: Text('Try again', style: TextStyle(fontSize: context.ui(20))),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
          child: Text('Enter this code on the Playhead TV website to approve this device.',
              style: TextStyle(fontSize: context.ui(20))),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
          child: Semantics(
            label: 'Pairing code: ${pin.replaceAll('-', ' ')}',
            child: ExcludeSemantics(
              child: Text(pin,
                  key: const Key('pairing-pin'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: context.ui(56), fontWeight: FontWeight.bold, letterSpacing: context.ui(6))),
            ),
          ),
        ),
        _qr(context),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui(24), vertical: context.ui(8)),
          child: Text(
            'On a phone or computer, open $_serverUrl/pin and enter the code. Sign in with your '
            'Playhead TV account and approve this device.',
            key: const Key('pairing-instructions'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: context.ui(20)),
          ),
        ),
      ],
    );
  }

  // Both escapes from a connection that will not work. The television wraps
  // them side by side; a phone stacks them at thumb size (lib/ui/first_run_metrics.dart).
  Widget _secondaryActions(BuildContext context) {
    final other = OutlinedButton(
      key: const Key('pairing-select-server-button'),
      onPressed: _goToServerUrl,
      child: Padding(
        padding: EdgeInsets.all(context.ui(10)),
        child: Text('Select another server', style: TextStyle(fontSize: context.ui(20))),
      ),
    );
    final manual = OutlinedButton(
      key: const Key('pairing-manual-button'),
      onPressed: _goToManual,
      child: Padding(
        padding: EdgeInsets.all(context.ui(10)),
        child: Text('Enter details manually', style: TextStyle(fontSize: context.ui(20))),
      ),
    );
    if (FirstRunMetrics.of(context.formFactor).fullWidthActions) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FirstRunAction(child: other),
        SizedBox(height: context.ui(12)),
        FirstRunAction(child: manual),
      ]);
    }
    return Wrap(spacing: context.ui(16), runSpacing: context.ui(12), children: [other, manual]);
  }

  Widget _buildPage(BuildContext context) {
    final body = FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: FocusReveal(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(vertical: context.ui(12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _modeSelector(context),
              if (_loading)
                Padding(
                  padding: EdgeInsets.all(context.ui(24)),
                  child: const Center(child: CircularProgressIndicator()),
                )
              else if (_mode == ConnectMode.credentials)
                _credentialsBody(context)
              else
                _codeBody(context),
              SizedBox(height: context.ui(12)),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: context.ui(24)),
                child: _secondaryActions(context),
              ),
            ],
          ),
        ),
      ),
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && _keyBindings?.resolve(event.logicalKey) == InputAction.back) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: context.formFactor == ClientFormFactor.tv
          ? TvSettingsSubpage(
              pageKey: 'pairing-page',
              title: 'Connect this device',
              body: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 40 * context.ui(1),
                ),
                child: body,
              ),
            )
          : Scaffold(
              key: const Key('pairing-page'),
              appBar: AppBar(
                title: const Text('Connect this device'),
                toolbarHeight: context.ui(kToolbarHeight),
              ),
              body: body,
            ),
    );
  }
}
