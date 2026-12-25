/// The vendor record inside a realtime-stream event payload.
///
/// The stream delivers a vendor record inside an envelope
/// (`{"data": {…record…}, "webhook": {…}}`). Everything downstream (the
/// canonical event mapping, sleep scoring) reads the bare record's own fields
/// (`id`, `start`, `end`, `score`), so the envelope has to come off first.
/// A payload that is already a bare record is returned as is.
Map<String, dynamic> ramenRecord(Map<String, dynamic> payload) {
  final data = payload['data'];
  if (data is Map && (payload.containsKey('webhook') || payload.length == 1)) {
    return Map<String, dynamic>.from(data);
  }
  return payload;
}
