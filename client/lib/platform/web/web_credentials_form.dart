// Real HTML sign-in form for the web client.
//
// Flutter web only puts a single transparent <input> in the DOM while a
// Flutter TextField is focused; a password manager (Bitwarden, Chrome, 1Password)
// cannot see the e-mail and password pair before that, so autofill fails. This
// platform view puts a normal <form> with labelled <input type="email"
// autocomplete="username"> and <input type="password"
// autocomplete="current-password"> in the DOM, syncs it with the Flutter
// controllers and lets the native form submit call PairingPage._signIn().
// The values are never logged.
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Lets the Flutter Connect button submit the HTML form, so password managers
/// see a real submit event (and can offer to save the credentials) instead of
/// only an XHR.
class WebCredentialsFormController {
  Object? _owner;
  bool Function()? _submit;

  void _attach(Object owner, bool Function() submit) {
    _owner = owner;
    _submit = submit;
  }

  void _detach(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _submit = null;
    }
  }

  /// Submits the DOM form when it is attached; returns false before that so
  /// the caller can fall back to calling its handler directly.
  bool submit() {
    final submit = _submit;
    if (submit == null) return false;
    return submit();
  }
}

const String _formMarkup = r'''
<style>
#playheadtv-sign-in {
  display: flex;
  flex-direction: column;
  gap: var(--ptv-gap);
  width: 100%;
  margin: 0;
  padding: 0;
  background: transparent;
}
#playheadtv-sign-in .ptv-field {
  position: relative;
  height: var(--ptv-field-height);
}
#playheadtv-sign-in .ptv-field label {
  position: absolute;
  top: -0.55em;
  left: 11px;
  z-index: 1;
  padding: 0 4px;
  background: var(--ptv-bg);
  color: var(--ptv-label);
  font-family: Roboto, Arial, sans-serif;
  font-size: var(--ptv-label-size);
  line-height: 1.2;
  pointer-events: none;
}
#playheadtv-sign-in .ptv-field input {
  box-sizing: border-box;
  width: 100%;
  height: 100%;
  margin: 0;
  padding: 0 14px;
  border: 1px solid var(--ptv-outline);
  border-radius: 4px;
  background-color: var(--ptv-bg);
  color: var(--ptv-text);
  caret-color: var(--ptv-text);
  font-family: Roboto, Arial, sans-serif;
  font-size: var(--ptv-font-size);
  line-height: 1.2;
  outline: none;
  -webkit-appearance: none;
  appearance: none;
}
#playheadtv-sign-in .ptv-field input:focus {
  border-color: var(--ptv-accent);
  box-shadow: 0 0 0 1px var(--ptv-accent) inset;
}
#playheadtv-sign-in .ptv-field input:disabled {
  opacity: 0.55;
}
#playheadtv-sign-in .ptv-field input:-webkit-autofill,
#playheadtv-sign-in .ptv-field input:-webkit-autofill:hover,
#playheadtv-sign-in .ptv-field input:-webkit-autofill:focus,
#playheadtv-sign-in .ptv-field input:-webkit-autofill:active {
  -webkit-box-shadow: 0 0 0 1000px var(--ptv-bg) inset;
  -webkit-text-fill-color: var(--ptv-text);
  caret-color: var(--ptv-text);
}
#playheadtv-sign-in .ptv-submit-proxy {
  position: absolute;
  left: -9999px;
  top: -9999px;
  width: 1px;
  height: 1px;
  margin: 0;
  padding: 0;
  border: 0;
  overflow: hidden;
  opacity: 0;
}
</style>
<div class="ptv-field">
  <label for="email">E-mail</label>
  <input id="email" name="email" type="email" autocomplete="username" inputmode="email"
    autocapitalize="none" autocorrect="off" spellcheck="false" autofocus required>
</div>
<div class="ptv-field">
  <label for="password">Password</label>
  <input id="password" name="password" type="password" autocomplete="current-password" required>
</div>
<button class="ptv-submit-proxy" type="submit" tabindex="-1" aria-hidden="true">Connect</button>
''';

/// The DOM side of [WebCredentialsForm]. Kept separate from the widget so a
/// browser test can exercise the real form without Flutter's platform-view
/// renderer (Chrome unit tests do not attach platform views).
class WebCredentialsFormBinding {
  final web.HTMLFormElement form;
  late final web.HTMLInputElement email;
  late final web.HTMLInputElement password;
  final ValueChanged<String> onEmailChanged;
  final ValueChanged<String> onPasswordChanged;
  final VoidCallback onSubmit;
  final ValueChanged<String>? onChanged;
  bool _disposed = false;

  WebCredentialsFormBinding({
    required this.form,
    required this.onEmailChanged,
    required this.onPasswordChanged,
    required this.onSubmit,
    this.onChanged,
  }) {
    form.id = 'playheadtv-sign-in';
    form.setAttribute('novalidate', '');
    form.setAttribute('autocomplete', 'on');
    form.setAttribute('method', 'post');
    form.setAttribute('action', '#');
    form.setAttribute('aria-label', 'Sign in with your Playhead TV account');
    form.innerHTML = _formMarkup.toJS;
    final emailInput = form.querySelector('#email');
    final passwordInput = form.querySelector('#password');
    if (emailInput == null || passwordInput == null) {
      throw StateError('web credentials form markup is missing its fields');
    }
    email = emailInput as web.HTMLInputElement;
    password = passwordInput as web.HTMLInputElement;
    email.addEventListener('input', ((web.Event _) => _handleEmailInput()).toJS);
    email.addEventListener('change', ((web.Event _) => _handleEmailInput()).toJS);
    email.addEventListener('blur', ((web.Event _) => _handleEmailInput(notify: false)).toJS);
    password.addEventListener('input', ((web.Event _) => _handlePasswordInput()).toJS);
    password.addEventListener('change', ((web.Event _) => _handlePasswordInput()).toJS);
    password.addEventListener('blur', ((web.Event _) => _handlePasswordInput(notify: false)).toJS);
    form.addEventListener(
      'submit',
      ((web.Event event) {
        event.preventDefault();
        if (_disposed) return;
        // Read the DOM right before submitting: some password managers fill
        // fields without an input event. Do not clear the error here: the
        // request is about to replace it.
        _handleEmailInput(notify: false);
        _handlePasswordInput(notify: false);
        onSubmit();
      }).toJS,
    );
  }

  void _handleEmailInput({bool notify = true}) {
    if (_disposed) return;
    final value = email.value;
    onEmailChanged(value);
    if (notify) onChanged?.call(value);
  }

  void _handlePasswordInput({bool notify = true}) {
    if (_disposed) return;
    final value = password.value;
    onPasswordChanged(value);
    if (notify) onChanged?.call(value);
  }

  void applyStyle({
    required Color background,
    required Color textColor,
    required Color labelColor,
    required Color outlineColor,
    required Color accentColor,
    required double fieldHeight,
    required double gap,
    required double fontSize,
    required double labelFontSize,
  }) {
    final style = form.style;
    style.setProperty('--ptv-bg', _hex(background));
    style.setProperty('--ptv-text', _hex(textColor));
    style.setProperty('--ptv-label', _hex(labelColor));
    style.setProperty('--ptv-outline', _hex(outlineColor));
    style.setProperty('--ptv-accent', _hex(accentColor));
    style.setProperty('--ptv-field-height', '${fieldHeight}px');
    style.setProperty('--ptv-gap', '${gap}px');
    style.setProperty('--ptv-font-size', '${fontSize}px');
    style.setProperty('--ptv-label-size', '${labelFontSize}px');
  }

  static String _hex(Color color) {
    final rgb = color.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  void setEnabled(bool enabled) {
    email.disabled = !enabled;
    password.disabled = !enabled;
  }

  /// Updates the DOM values from the Flutter controllers without fighting an
  /// active edit (input events keep the two sides equal).
  void setValues({required String emailValue, required String passwordValue}) {
    if (email.value != emailValue) email.value = emailValue;
    if (password.value != passwordValue) password.value = passwordValue;
  }

  /// Submits the native form when it is attached; false lets the caller fall
  /// back to calling its handler directly.
  bool submit() {
    if (_disposed || !form.isConnected) return false;
    form.requestSubmit();
    return true;
  }

  void dispose() {
    _disposed = true;
  }
}

class WebCredentialsForm extends StatefulWidget {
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
  State<WebCredentialsForm> createState() => _WebCredentialsFormState();
}

class _WebCredentialsFormState extends State<WebCredentialsForm> {
  WebCredentialsFormBinding? _binding;
  late final bool Function() _submitCallback = _submitForm;
  web.ResizeObserver? _focusObserver;
  bool _focusScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller._attach(this, _submitCallback);
  }

  @override
  void didUpdateWidget(covariant WebCredentialsForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this, _submitCallback);
    }
    _applyStyle();
    _applyEnabled();
    if (widget.autofocus) _scheduleInitialFocus();
  }

  @override
  void dispose() {
    _focusObserver?.disconnect();
    _focusObserver = null;
    widget.controller._detach(this);
    _binding?.dispose();
    _binding = null;
    super.dispose();
  }

  void _setController(TextEditingController controller, String value) {
    if (controller.text == value) return;
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _applyStyle() {
    _binding?.applyStyle(
      background: widget.background,
      textColor: widget.textColor,
      labelColor: widget.labelColor,
      outlineColor: widget.outlineColor,
      accentColor: widget.accentColor,
      fieldHeight: widget.fieldHeight,
      gap: widget.gap,
      fontSize: widget.fontSize,
      labelFontSize: widget.labelFontSize,
    );
  }

  void _applyEnabled() => _binding?.setEnabled(widget.enabled);

  bool _submitForm() {
    final binding = _binding;
    return binding != null && binding.submit();
  }

  void _scheduleInitialFocus() {
    if (_focusScheduled) return;
    final binding = _binding;
    if (binding == null) return;
    final form = binding.form;
    _focusScheduled = true;
    _focusObserver = web.ResizeObserver(
      ((JSArray<web.ResizeObserverEntry> entries, web.ResizeObserver observer) {
        if (!form.isConnected) return;
        observer.disconnect();
        _focusObserver = null;
        if (mounted && widget.autofocus) binding.email.focus();
      }).toJS,
    );
    _focusObserver!.observe(form);
  }

  void _onElementCreated(Object element) {
    final form = element as web.HTMLFormElement;
    final binding = WebCredentialsFormBinding(
      form: form,
      onEmailChanged: (value) => _setController(widget.emailController, value),
      onPasswordChanged: (value) => _setController(widget.passwordController, value),
      onSubmit: () {
        if (mounted) widget.onSubmit();
      },
      onChanged: widget.onChanged,
    );
    _binding?.dispose();
    _binding = binding;
    _applyStyle();
    _applyEnabled();
    // Only seed the DOM when the form is created (for example after a switch
    // to Pairing code and back). While mounted the DOM is the source of truth:
    // writing controllers back on every blur would erase an autofilled
    // password that has not reached its controller yet.
    binding.setValues(
      emailValue: widget.emailController.text,
      passwordValue: widget.passwordController.text,
    );
    if (widget.autofocus) _scheduleInitialFocus();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: widget.padding,
      child: SizedBox(
        width: double.infinity,
        height: widget.fieldHeight * 2 + widget.gap,
        child: ExcludeSemantics(
          child: HtmlElementView.fromTagName(
            tagName: 'form',
            onElementCreated: _onElementCreated,
          ),
        ),
      ),
    );
  }
}
