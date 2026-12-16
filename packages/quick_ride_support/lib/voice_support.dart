/// A future microphone adapter must obtain fresh server permission before
/// starting capture, stop on revocation, and send text through existing tickets.
abstract interface class VoiceSupport {
  Future<bool> authorized(String ticketId);
  Stream<String> transcribe(String ticketId);
  Future<void> stop();
}
