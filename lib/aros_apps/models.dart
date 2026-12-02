/// One entry of the native app list shown on the Apps page.
class ArosApp {
  const ArosApp({
    required this.id,
    required this.name,
    this.tagline = '',
    this.colour = defaultColour,
    this.logoPath = '',
  });

  static const int defaultColour = 0xff2a3142;

  final String id;
  final String name;
  final String tagline;

  /// Opaque ARGB tile colour.
  final int colour;

  /// SVG path data for a 24x24 view box; empty when the app has no logo.
  final String logoPath;

  String get initial => name.isEmpty ? '?' : name.substring(0, 1).toUpperCase();

  /// The logo as a complete SVG document, or null when there is no logo.
  String? get logoSvg => logoPath.isEmpty
      ? null
      : '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
            '<path fill="#FFFFFF" d="$logoPath"/></svg>';
}

class ArosAppLaunchResult {
  const ArosAppLaunchResult({
    required this.ok,
    this.error = '',
    this.embedded = false,
  });

  final bool ok;
  final String error;

  /// The app is shown inside the media center instead of in its own window.
  final bool embedded;
}

enum ArosVideoRender { gpu, cpu }

class ArosVideoSettings {
  const ArosVideoSettings({
    this.render = ArosVideoRender.gpu,
    this.active = '',
    this.saved,
  });

  /// What the next video will be drawn with.
  final ArosVideoRender render;

  /// What the current video is drawn with: 'gpu', 'cpu', 'idle', or '' when
  /// the player did not say.
  final String active;

  /// Whether a change was stored; null when the reply was not to a change.
  final bool? saved;
}

final _blockHeader = RegExp(r'^\[([^\[\]]+)\]$');
final _hexColour = RegExp(r'^#?([0-9a-fA-F]{6})$');
final _pathData = RegExp(r'^[0-9a-zA-Z .,+\-]+$');

/// Parses the reply of the `list` request on the apps channel.
///
/// Anything that is not understood is skipped; the result is never an error.
List<ArosApp> parseArosApps(String text) {
  final apps = <ArosApp>[];
  final seen = <String>{};
  String? id;
  var fields = <String, String>{};

  void finish() {
    final current = id;
    if (current == null || !seen.add(current)) return;
    final name = fields['name'] ?? '';
    final colour = _hexColour.firstMatch(fields['colour'] ?? '');
    final logo = fields['logo'] ?? '';
    apps.add(
      ArosApp(
        id: current,
        name: name.isEmpty ? current : name,
        tagline: fields['tagline'] ?? '',
        colour: colour == null
            ? ArosApp.defaultColour
            : 0xff000000 | int.parse(colour.group(1)!, radix: 16),
        logoPath: _pathData.hasMatch(logo) ? logo : '',
      ),
    );
  }

  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final header = _blockHeader.firstMatch(line);
    if (header != null) {
      finish();
      final value = header.group(1)!.trim();
      id = value.isEmpty ? null : value;
      fields = <String, String>{};
      continue;
    }
    final separator = line.indexOf('=');
    if (id == null || separator <= 0) continue;
    fields[line.substring(0, separator).trim().toLowerCase()] = line
        .substring(separator + 1)
        .trim();
  }
  finish();
  return apps;
}

/// Splits a `key=value` line reply into a map.
Map<String, String> parseArosKeyValues(String text) {
  final values = <String, String>{};
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    final separator = line.indexOf('=');
    if (separator > 0) {
      values[line.substring(0, separator).trim()] = line
          .substring(separator + 1)
          .trim();
    }
  }
  return values;
}

ArosAppLaunchResult parseArosAppLaunch(String text) {
  final values = parseArosKeyValues(text);
  return ArosAppLaunchResult(
    ok: values['ok'] == '1',
    error: values['error'] ?? '',
    embedded: values['embedded'] == '1',
  );
}

/// Parses a video channel reply; null when the reply carries no setting.
ArosVideoSettings? parseArosVideoSettings(String text) {
  final values = parseArosKeyValues(text);
  final render = values['render'];
  if (render != 'gpu' && render != 'cpu') return null;
  final saved = values['saved'];
  return ArosVideoSettings(
    render: render == 'cpu' ? ArosVideoRender.cpu : ArosVideoRender.gpu,
    active: values['active'] ?? '',
    saved: saved == null ? null : saved == '1',
  );
}
