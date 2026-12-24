// Non-web placeholder for the conditional export in
// lib/widgets/web_credentials_form.dart. Native builds draw the Material
// fields in PairingPage; the class keeps the same constructor so the page
// type-checks on every target.
import 'package:flutter/material.dart';

class WebCredentialsFormController {
  bool submit() => false;
}

class WebCredentialsForm extends StatelessWidget {
  final WebCredentialsFormController controller;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final bool enabled;
  final bool autofocus;
  final VoidCallback onSubmit;
  final ValueChanged<String>? onChanged;
  final EdgeInsets padding;
  final double fieldHeight;
  final double gap;
  final double fontSize;
  final double labelFontSize;
  final Color background;
  final Color textColor;
  final Color labelColor;
  final Color outlineColor;
  final Color accentColor;

  const WebCredentialsForm({
    super.key,
    required this.controller,
    required this.emailController,
    required this.passwordController,
    required this.enabled,
    required this.autofocus,
    required this.onSubmit,
    this.onChanged,
    required this.padding,
    required this.fieldHeight,
    required this.gap,
    required this.fontSize,
    required this.labelFontSize,
    required this.background,
    required this.textColor,
    required this.labelColor,
    required this.outlineColor,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
