// The build's version, set by the packaging script with
// `--dart-define=PLAYHEADTV_CLIENT_VERSION=X.Y.Z`; a development build is
// "0.0.0-dev" and is never confirmed or updated.
const appVersion = String.fromEnvironment('PLAYHEADTV_CLIENT_VERSION', defaultValue: '0.0.0-dev');
