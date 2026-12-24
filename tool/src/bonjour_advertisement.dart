/// Builds argument-vector values for a fake scanner Bonjour advertisement.
List<String> bonjourAdvertisementArguments(String name, int port) {
  if (name.trim().isEmpty) throw ArgumentError.value(name, 'name');
  if (port < 1 || port > 65535) {
    throw RangeError.range(port, 1, 65535, 'port');
  }
  return ['-R', name, '_uscan._tcp', 'local.', '$port'];
}
