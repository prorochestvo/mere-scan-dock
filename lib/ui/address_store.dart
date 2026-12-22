import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the last scanner address across launches.
abstract interface class AddressStore {
  Future<String?> load();
  Future<void> save(String address);
}

/// Stores the address with `shared_preferences`, as the plan names.
class PreferencesAddressStore implements AddressStore {
  static const _key = 'scanner_address';

  @override
  Future<String?> load() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  @override
  Future<void> save(String address) async {
    await (await SharedPreferences.getInstance()).setString(_key, address);
  }
}
