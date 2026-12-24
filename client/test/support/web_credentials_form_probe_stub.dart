// Non-web placeholder for the conditional import in the Chrome test.
class WebCredentialsFormProbe {
  static WebCredentialsFormProbe attach({
    required void Function(String) onEmailChanged,
    required void Function(String) onPasswordChanged,
    required void Function() onSubmit,
    void Function(String)? onChanged,
  }) =>
      throw UnsupportedError('web only');

  String get formAutocomplete => '';
  bool get formNoValidate => false;
  bool get formHasLabel => false;
  String get emailType => '';
  String get emailAutocomplete => '';
  String get emailName => '';
  String? get emailLabel => null;
  String get emailValue => '';
  bool get emailDisabled => false;
  String get passwordType => '';
  String get passwordAutocomplete => '';
  String get passwordName => '';
  String? get passwordLabel => null;
  String get passwordValue => '';
  bool get passwordDisabled => false;
  bool get hasSubmitButton => false;
  void fillEmail(String value) {}
  void setEmailValueSilently(String value) {}
  void fillPassword(String value) {}
  void setValues({required String email, required String password}) {}
  void setEnabled(bool enabled) {}
  bool submit() => false;
  void dispose() {}
}
