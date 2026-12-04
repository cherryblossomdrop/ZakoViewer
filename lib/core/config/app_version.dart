import 'dart:convert';

const String kAppVersionName = '2.0.10';
const int kAppBuildNumber = 90;
const String kAppDisplayVersion = '版本 $kAppVersionName ($kAppBuildNumber)';

/// Base64 unlock cipher derived strictly from [kAppVersionName].
String get kAppVersionUnlockCipher => base64Encode(utf8.encode(kAppVersionName));

/// Returns whether [input] strictly matches the Base64 [kAppVersionUnlockCipher].
bool isVersionUnlockCipher(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return false;
  return trimmed == kAppVersionUnlockCipher;
}
