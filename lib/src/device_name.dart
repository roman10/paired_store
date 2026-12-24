/// The most characters a device's name may have, so lists of devices stay
/// readable and a device record stays small.
const deviceNameMaxLength = 40;

/// [raw] as a device name: trimmed, and cut at [deviceNameMaxLength]
/// characters. Null when nothing is left, so the caller keeps the name it
/// had or offers a default.
String? cleanDeviceName(String raw) {
  var name = raw.trim();
  final runes = name.runes;
  if (runes.length > deviceNameMaxLength) {
    name = String.fromCharCodes(runes.take(deviceNameMaxLength)).trimRight();
  }
  return name.isEmpty ? null : name;
}
