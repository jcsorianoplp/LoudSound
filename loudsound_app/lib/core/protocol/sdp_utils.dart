const Map<String, String> _opusMusicParams = {
  'minptime': '10',
  'useinbandfec': '1',
  'stereo': '1',
  'sprop-stereo': '1',
  'maxaveragebitrate': '192000',
  'cbr': '1',
  'usedtx': '0',
};

/// Injects high-fidelity stereo 192kbps Opus music parameters into WebRTC SDP.
String tuneOpusMusicSdp(String sdp) {
  final newline = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(RegExp(r'\r?\n'));

  String? opusPayloadType;
  final rtpmapRegex = RegExp(r'^a=rtpmap:(\d+)\s+opus/48000(?:/2)?', caseSensitive: false);
  for (final line in lines) {
    final match = rtpmapRegex.firstMatch(line);
    if (match != null) {
      opusPayloadType = match.group(1);
      break;
    }
  }

  if (opusPayloadType == null) {
    return sdp;
  }

  final fmtpPrefix = 'a=fmtp:$opusPayloadType ';
  var foundFmtp = false;
  final output = <String>[];

  for (final line in lines) {
    if (line.startsWith(fmtpPrefix)) {
      foundFmtp = true;
      final existing = line.substring(fmtpPrefix.length).trim();
      final params = <String, String>{};
      for (final part in existing.split(';')) {
        final trimmed = part.trim();
        if (trimmed.isEmpty) continue;
        final idx = trimmed.indexOf('=');
        if (idx > 0) {
          params[trimmed.substring(0, idx).trim()] =
              trimmed.substring(idx + 1).trim();
        }
      }
      params.addAll(_opusMusicParams);
      final encoded = params.entries.map((e) => '${e.key}=${e.value}').join(';');
      output.add('$fmtpPrefix$encoded');
    } else {
      output.add(line);
    }
  }

  if (!foundFmtp) {
    final withFmtp = <String>[];
    final encoded =
        _opusMusicParams.entries.map((e) => '${e.key}=${e.value}').join(';');
    final rtpmapPrefix = 'a=rtpmap:$opusPayloadType ';
    for (final line in output) {
      withFmtp.add(line);
      if (line.startsWith(rtpmapPrefix)) {
        withFmtp.add('$fmtpPrefix$encoded');
      }
    }
    return withFmtp.join(newline);
  }

  return output.join(newline);
}

