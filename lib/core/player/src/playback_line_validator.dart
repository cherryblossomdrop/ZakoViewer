import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Zero-trust validation of candidate playback lines: every URL and header
/// set crossing into the player is re-audited here, independently of the
/// coordinator's selection logic.
class PlaybackLineValidator {
  const PlaybackLineValidator({this.allowLoopbackForTest = false});

  final bool allowLoopbackForTest;

  /// Drops lines whose URL fails downstream validation and sanitizes the
  /// headers of the survivors.
  List<VideoStreamLine> filterLines(List<VideoStreamLine> lines) {
    final safe = <VideoStreamLine>[];
    for (final line in lines) {
      final validUrl = tryValidateUrl(line.url);
      if (validUrl == null) continue;
      safe.add(VideoStreamLine(
        id: line.id,
        name: line.name,
        url: validUrl,
        headers: trySanitizeHeaders(line.headers),
        isDirect: line.isDirect,
      ));
    }
    return safe;
  }

  /// Validates [urls] in order, dropping failures and duplicates.
  List<String> validateOrderedUrls(List<String> urls) {
    final seen = <String>{};
    final out = <String>[];
    for (final u in urls) {
      final valid = tryValidateUrl(u);
      if (valid != null && seen.add(valid)) out.add(valid);
    }
    return out;
  }

  String? tryValidateUrl(String raw) {
    try {
      return JsNetworkGuard.validateDownstreamUrl(
        raw,
        allowLoopbackForTest: allowLoopbackForTest,
      ).toString();
    } catch (_) {
      return null;
    }
  }

  Map<String, String> trySanitizeHeaders(Map<String, String> headers) {
    try {
      return sanitizeHttpHeaders(headers);
    } catch (_) {
      return const {};
    }
  }

  /// Picks the line matching [preferredLabel] by name or URL, else the first.
  static CdnNode selectPreferredNode(
    List<VideoStreamLine> lines,
    String preferredLabel, {
    required List<Map<String, String>> headersList,
  }) {
    final normalized = preferredLabel.trim();
    for (var i = 0; i < lines.length; i++) {
      if (normalized == lines[i].name || normalized == lines[i].url) {
        return CdnNode(
          index: i,
          name: lines[i].name,
          url: lines[i].url,
          headers: headersList[i],
        );
      }
    }
    return CdnNode(
      index: 0,
      name: lines.first.name,
      url: lines.first.url,
      headers: headersList.first,
    );
  }
}
