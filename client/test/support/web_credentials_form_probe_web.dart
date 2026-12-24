import 'package:client/platform/web/web_credentials_form.dart';
import 'package:web/web.dart' as web;

class WebCredentialsFormProbe {
  final web.HTMLFormElement _form;
  final WebCredentialsFormBinding _binding;

  WebCredentialsFormProbe._(this._form, this._binding);

  static WebCredentialsFormProbe attach({
    required void Function(String) onEmailChanged,
    required void Function(String) onPasswordChanged,
    required void Function() onSubmit,
    void Function(String)? onChanged,
  }) {
    final form = web.HTMLFormElement();
    web.document.body!.appendChild(form);
    final binding = WebCredentialsFormBinding(
      form: form,
      onEmailChanged: onEmailChanged,
      onPasswordChanged: onPasswordChanged,
      onSubmit: onSubmit,
      onChanged: onChanged,
    );
    return WebCredentialsFormProbe._(form, binding);
  }

  String get formAutocomplete => _form.getAttribute('autocomplete') ?? '';
  bool get formNoValidate => _form.hasAttribute('novalidate');
  bool get formHasLabel => (_form.getAttribute('aria-label') ?? '').isNotEmpty;
  String get emailType => _binding.email.type;
  String get emailAutocomplete => _binding.email.getAttribute('autocomplete') ?? '';
  String get emailName => _binding.email.name;
  String? get emailLabel => _binding.email.labels?.item(0)?.textContent;
  String get emailValue => _binding.email.value;
  bool get emailDisabled => _binding.email.disabled;
  String get passwordType => _binding.password.type;
  String get passwordAutocomplete => _binding.password.getAttribute('autocomplete') ?? '';
  String get passwordName => _binding.password.name;
  String? get passwordLabel => _binding.password.labels?.item(0)?.textContent;
  String get passwordValue => _binding.password.value;
  bool get passwordDisabled => _binding.password.disabled;
  bool get hasSubmitButton => _form.querySelector('button[type="submit"]') != null;

  void fillEmail(String value) {
    _binding.email
      ..value = value
      ..dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));
  }

  void setEmailValueSilently(String value) {
    _binding.email.value = value;
  }

  void fillPassword(String value) {
    _binding.password
      ..value = value
      ..dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));
  }

  void setValues({required String email, required String password}) {
    _binding.setValues(emailValue: email, passwordValue: password);
  }

  void setEnabled(bool enabled) => _binding.setEnabled(enabled);

  bool submit() => _binding.submit();

  void dispose() {
    _binding.dispose();
    _form.remove();
  }
}
