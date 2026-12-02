import 'dart:convert';

/// SFW Chinese poetic steganography cipher codec compatible with Android v1.x.
abstract final class ShareCipherCodec {
  static const String cipherMarker = '鹤鸣九皋声闻野';

  static const List<String> _alphabet = [
    '松', '竹', '梅', '兰', '菊', '荷', '柏', '枫',
    '云', '月', '星', '泉', '石', '溪', '风', '雨',
  ];

  static final Map<String, int> _reverseMap = {
    for (var i = 0; i < _alphabet.length; i++) _alphabet[i]: i,
  };

  /// Encodes a [videoId] into a natural SFW Chinese poetic string.
  static String encode(String videoId) {
    final trimmed = videoId.trim();
    final bytes = utf8.encode(trimmed);
    final buffer = StringBuffer();
    for (final byte in bytes) {
      final unsigned = byte & 0xFF;
      buffer.write(_alphabet[unsigned >> 4]);
      buffer.write(_alphabet[unsigned & 0x0F]);
    }
    return '春水碧于天，画船听雨眠。$cipherMarker【$buffer】明月松间照，清泉石上流。';
  }

  /// Formats share text using either SFW poetic cipher or a direct canonical URL.
  static String formatShareText({
    required String videoId,
    required String title,
    required bool sfwCipherShare,
    required bool shareIncludeTitle,
  }) {
    final body = sfwCipherShare ? encode(videoId) : 'https://zako.moe/v/$videoId';
    if (shareIncludeTitle && title.trim().isNotEmpty) {
      return '$title\n$body';
    }
    return body;
  }

  /// Checks whether [text] carries the steganography marker.
  static bool containsCipherMarker(String text) {
    return text.contains(cipherMarker);
  }

  /// Decodes a poetic cipher back into its original video ID, or `null` if invalid.
  static String? decode(
    String text, {
    void Function(String reason)? onDecodeFailure,
  }) {
    if (!containsCipherMarker(text)) {
      onDecodeFailure?.call('Missing share cipher marker');
      return null;
    }
    try {
      final markerIndex = text.indexOf(cipherMarker);
      final afterMarker = text.substring(markerIndex + cipherMarker.length);

      String rawChars = afterMarker;
      final cnStart = afterMarker.indexOf('【');
      final cnEnd = cnStart >= 0 ? afterMarker.indexOf('】', cnStart + 1) : -1;
      if (cnStart >= 0 && cnEnd > cnStart) {
        rawChars = afterMarker.substring(cnStart + 1, cnEnd);
      } else {
        final asciiStart = afterMarker.indexOf('[');
        final asciiEnd =
            asciiStart >= 0 ? afterMarker.indexOf(']', asciiStart + 1) : -1;
        if (asciiStart >= 0 && asciiEnd > asciiStart) {
          rawChars = afterMarker.substring(asciiStart + 1, asciiEnd);
        }
      }

      final chars = rawChars.split('').where(_reverseMap.containsKey).toList();
      if (chars.isEmpty || chars.length.isOdd) {
        onDecodeFailure?.call(
          'Invalid poetic cipher character length: ${chars.length}',
        );
        return null;
      }

      final bytes = <int>[];
      for (var i = 0; i < chars.length; i += 2) {
        final high = _reverseMap[chars[i]];
        final low = _reverseMap[chars[i + 1]];
        if (high == null || low == null) {
          onDecodeFailure?.call('Unmapped poetic cipher character');
          return null;
        }
        bytes.add((high << 4) | low);
      }

      final decoded = utf8.decode(bytes).trim();
      if (decoded.isEmpty) {
        onDecodeFailure?.call('Decoded share cipher payload is empty');
        return null;
      }
      return decoded;
    } on FormatException catch (e) {
      onDecodeFailure?.call(
        'Invalid UTF-8 payload in share cipher: ${e.message}',
      );
      return null;
    }
  }
}
