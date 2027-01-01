import Testing

/// The suites that encode video, one test at a time. The Mac has few video
/// encoders, and the app too encodes one video at a time; side by side these
/// tests ran out of encoders and failed on a busy Mac.
@Suite(.serialized)
enum VideoTests {}
