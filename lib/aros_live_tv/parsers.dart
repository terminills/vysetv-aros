import 'models.dart';

class ArosM3uParser {
  const ArosM3uParser();

  List<ArosChannel> parse(String text) {
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final channels = <ArosChannel>[];
    Map<String, String> attributes = const <String, String>{};
    var pendingName = '';
    var pendingGroup = '';

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        final comma = _outsideQuotesComma(line);
        final metadata = comma < 0 ? line : line.substring(0, comma);
        pendingName = comma < 0 ? '' : line.substring(comma + 1).trim();
        attributes = _attributes(metadata);
        pendingGroup = attributes['group-title'] ?? '';
        continue;
      }
      if (line.startsWith('#EXTGRP:')) {
        pendingGroup = line.substring('#EXTGRP:'.length).trim();
        continue;
      }
      if (line.startsWith('#')) continue;
      if (!_isPlayableAddress(line)) continue;

      final name = pendingName.isNotEmpty
          ? pendingName
          : (attributes['tvg-name']?.isNotEmpty ?? false)
          ? attributes['tvg-name']!
          : _nameFromAddress(line);
      channels.add(
        ArosChannel(
          id: attributes['tvg-id'] ?? '',
          name: name,
          logoAddress: attributes['tvg-logo'] ?? '',
          group: pendingGroup.isEmpty ? 'Other' : pendingGroup,
          streamAddress: line,
        ),
      );
      attributes = const <String, String>{};
      pendingName = '';
      pendingGroup = '';
    }
    return channels;
  }

  static int _outsideQuotesComma(String value) {
    var quoted = false;
    for (var i = 0; i < value.length; i++) {
      if (value.codeUnitAt(i) == 34) quoted = !quoted;
      if (!quoted && value.codeUnitAt(i) == 44) return i;
    }
    return -1;
  }

  static Map<String, String> _attributes(String metadata) {
    final result = <String, String>{};
    final pattern = RegExp(
      r'''([A-Za-z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s,]+))''',
    );
    for (final match in pattern.allMatches(metadata)) {
      result[match.group(1)!.toLowerCase()] =
          match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
    }
    return result;
  }

  static bool _isPlayableAddress(String value) {
    final lower = value.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('rtmp://') ||
        lower.startsWith('rtmps://') ||
        lower.startsWith('rtsp://') ||
        lower.startsWith('udp://') ||
        lower.startsWith('rtp://') ||
        lower.startsWith('mms://') ||
        lower.startsWith('mmsh://') ||
        value.contains(':');
  }

  static String _nameFromAddress(String value) {
    final slash = value.lastIndexOf('/');
    final colon = value.lastIndexOf(':');
    final cut = slash > colon ? slash : colon;
    final raw = cut < 0 ? value : value.substring(cut + 1);
    return Uri.decodeComponent(raw.isEmpty ? 'Channel' : raw);
  }
}

class ArosXmltvParser {
  const ArosXmltvParser();

  ArosGuide parse(String text) {
    final names = <String, String>{};
    final programmes = <ArosGuideProgramme>[];
    final channelPattern = RegExp(
      r'<channel\b([^>]*)>([\s\S]*?)</channel>',
      caseSensitive: false,
    );
    for (final match in channelPattern.allMatches(text)) {
      final id = _attribute(match.group(1)!, 'id');
      final name = _element(match.group(2)!, 'display-name');
      if (id.isNotEmpty && name.isNotEmpty) names[id] = name;
    }

    final programmePattern = RegExp(
      r'<programme\b([^>]*)>([\s\S]*?)</programme>',
      caseSensitive: false,
    );
    for (final match in programmePattern.allMatches(text)) {
      final attrs = match.group(1)!;
      final start = _time(_attribute(attrs, 'start'));
      final stop = _time(_attribute(attrs, 'stop'));
      final channel = _attribute(attrs, 'channel');
      final title = _element(match.group(2)!, 'title');
      if (start == null || stop == null || channel.isEmpty || title.isEmpty) {
        continue;
      }
      programmes.add(
        ArosGuideProgramme(
          channelId: channel,
          title: title,
          start: start,
          stop: stop,
          description: _element(match.group(2)!, 'desc'),
        ),
      );
    }
    return ArosGuide(programmes: programmes, channelNames: names);
  }

  static String _attribute(String attributes, String name) {
    final match = RegExp(
      '$name\\s*=\\s*["\\\']([^"\\\']*)["\\\']',
      caseSensitive: false,
    ).firstMatch(attributes);
    return match == null ? '' : _entities(match.group(1)!);
  }

  static String _element(String body, String name) {
    final match = RegExp(
      '<$name\\b[^>]*>([\\s\\S]*?)</$name>',
      caseSensitive: false,
    ).firstMatch(body);
    return match == null
        ? ''
        : _entities(match.group(1)!.replaceAll(RegExp(r'<[^>]+>'), '')).trim();
  }

  static DateTime? _time(String value) {
    final match = RegExp(
      r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-])(\d{2})(\d{2}))?',
    ).firstMatch(value.trim());
    if (match == null) return null;
    var time = DateTime.utc(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
    if (match.group(7) != null) {
      final offset = Duration(
        hours: int.parse(match.group(8)!),
        minutes: int.parse(match.group(9)!),
      );
      time = match.group(7) == '+' ? time.subtract(offset) : time.add(offset);
    }
    return time;
  }

  static String _entities(String value) => value
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
}
