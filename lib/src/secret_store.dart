/// Small secrets in the platform's keystore (Keychain, Android Keystore):
/// certificates, credentials and the addresses of paired hosts. The app
/// provides it. Never put them in a database, backup or log.
abstract interface class SecretStore {
  Future<String?> read(String name);
  Future<void> write(String name, String value);
  Future<void> delete(String name);
}
