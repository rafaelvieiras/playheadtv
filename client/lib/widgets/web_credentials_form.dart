// The sign-in fields of the connect screen. On the web this resolves to real
// HTML inputs (lib/platform/web/web_credentials_form.dart) so password
// managers and screen readers can see them; everywhere else it is a stub and
// PairingPage draws its Material TextFields.
export '../platform/web/web_credentials_form_stub.dart'
    if (dart.library.js_interop) '../platform/web/web_credentials_form.dart';
