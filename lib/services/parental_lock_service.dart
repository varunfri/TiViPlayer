import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import '../providers/tv_state_provider.dart';
import '../ui/theme.dart';
import '../ui/widgets/tv_focusable.dart';
import 'app_platform.dart';

/// Handles Parental Control authentication using `local_auth` (biometrics /
/// device credentials) with a universal 4-digit PIN fallback.
class ParentalLockService {
  static final LocalAuthentication _auth = LocalAuthentication();

  static Future<bool> canUseBiometrics() async {
    if (kIsWeb ||
        (!AppPlatform.isAndroid &&
            !AppPlatform.isIOS &&
            !AppPlatform.isMacOS &&
            !AppPlatform.isWindows)) {
      return false;
    }
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheck = await _auth.canCheckBiometrics;
      return supported || canCheck;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> authenticateBiometric({
    String reason = 'Authenticate to unlock protected playlist',
  }) async {
    try {
      return await _auth.authenticate(localizedReason: reason);
    } catch (_) {
      return false;
    }
  }

  /// Prompts the user to unlock using Biometrics (if enabled & supported)
  /// or the configured 4-digit Parental PIN.
  static Future<bool> promptUnlock(
    BuildContext context,
    TvStateProvider tvState, {
    String title = 'Playlist Locked',
  }) async {
    if (tvState.useBiometricForLock && await canUseBiometrics()) {
      final ok = await authenticateBiometric(reason: 'Unlock "$title"');
      if (ok) return true;
    }

    if (!context.mounted) return false;
    if (!tvState.hasParentalPin) {
      // No PIN configured and biometric was unavailable/cancelled
      return false;
    }

    final verified = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) =>
          _PinVerifyDialog(title: title, onVerify: tvState.verifyParentalPin),
    );
    return verified == true;
  }

  /// Prompts the user to create or update a 4-digit Parental PIN.
  static Future<String?> promptSetPin(
    BuildContext context, {
    bool isChanging = false,
  }) async {
    return showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _PinSetupDialog(isChanging: isChanging),
    );
  }
}

class _PinVerifyDialog extends StatefulWidget {
  final String title;
  final bool Function(String pin) onVerify;

  const _PinVerifyDialog({required this.title, required this.onVerify});

  @override
  State<_PinVerifyDialog> createState() => _PinVerifyDialogState();
}

class _PinVerifyDialogState extends State<_PinVerifyDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final pin = _controller.text.trim();
    if (pin.length < 4) {
      setState(() => _error = 'Enter 4-digit PIN');
      return;
    }
    if (widget.onVerify(pin)) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _error = 'Incorrect PIN';
        _controller.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: TvTheme.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: TvTheme.borderSubtle),
      ),
      title: Row(
        children: [
          const Icon(Icons.lock_rounded, color: Colors.amberAccent, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, color: Colors.white),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Enter your 4-digit Parental Control PIN to continue.',
            style: TextStyle(fontSize: 13, color: TvTheme.textMuted),
          ),
          const SizedBox(height: 14),
          TvAdaptiveTextField(
            controller: _controller,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            isNumeric: true,
            maxLength: 4,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 22,
              letterSpacing: 12,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
            decoration: InputDecoration(
              counterText: '',
              hintText: '••••',
              hintStyle: const TextStyle(color: Colors.white24),
              errorText: _error,
              filled: true,
              fillColor: Colors.black26,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: TvTheme.borderSubtle),
              ),
            ),
            onSubmitted: (_) => _submit(),
            onChanged: (v) {
              if (_error != null) setState(() => _error = null);
              if (v.length == 4) _submit();
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: TvTheme.primary),
          onPressed: _submit,
          child: const Text('Unlock'),
        ),
      ],
    );
  }
}

class _PinSetupDialog extends StatefulWidget {
  final bool isChanging;

  const _PinSetupDialog({required this.isChanging});

  @override
  State<_PinSetupDialog> createState() => _PinSetupDialogState();
}

class _PinSetupDialogState extends State<_PinSetupDialog> {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final p1 = _pinCtrl.text.trim();
    final p2 = _confirmCtrl.text.trim();
    if (p1.length != 4 || int.tryParse(p1) == null) {
      setState(() => _error = 'PIN must be 4 digits');
      return;
    }
    if (p1 != p2) {
      setState(() => _error = 'PINs do not match');
      return;
    }
    Navigator.of(context).pop(p1);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: TvTheme.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: TvTheme.borderSubtle),
      ),
      title: Row(
        children: [
          const Icon(
            Icons.shield_outlined,
            color: TvTheme.primaryAccent,
            size: 22,
          ),
          const SizedBox(width: 10),
          Text(
            widget.isChanging ? 'Change Parental PIN' : 'Set Parental PIN',
            style: const TextStyle(fontSize: 16, color: Colors.white),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TvAdaptiveTextField(
            controller: _pinCtrl,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            isNumeric: true,
            maxLength: 4,
            decoration: InputDecoration(
              counterText: '',
              labelText: 'New 4-Digit PIN',
              filled: true,
              fillColor: Colors.black26,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TvAdaptiveTextField(
            controller: _confirmCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            isNumeric: true,
            maxLength: 4,
            decoration: InputDecoration(
              counterText: '',
              labelText: 'Confirm PIN',
              errorText: _error,
              filled: true,
              fillColor: Colors.black26,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: TvTheme.primary),
          onPressed: _save,
          child: const Text('Save PIN'),
        ),
      ],
    );
  }
}
