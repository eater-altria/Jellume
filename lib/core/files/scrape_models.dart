import 'metadata_models.dart';

export 'metadata_models.dart' show MediaKind, ScrapeMode, ScrapeOptions;

enum ScrapeStatus {
  queued,
  scanning,
  scraping,
  paused,
  completed,
  partiallyCompleted,
  failed,
  cancelled,
  interrupted;

  bool get terminal => switch (this) {
    completed || partiallyCompleted || failed || cancelled => true,
    _ => false,
  };
  bool get active => this == queued || this == scanning || this == scraping;
}

enum ResultKind { success, failed, skipped, pending }

final class ScrapeTask {
  const ScrapeTask({
    required this.id,
    required this.serverId,
    required this.root,
    required this.options,
    required this.status,
    required this.created,
    this.started,
    this.finished,
    this.scanned = 0,
    this.total = 0,
    this.success = 0,
    this.failed = 0,
    this.skipped = 0,
    this.pending = 0,
    this.directoryErrors = 0,
    this.enumerated = false,
    this.current,
    this.error,
  });
  final String id, serverId, root;
  final ScrapeOptions options;
  final ScrapeStatus status;
  final DateTime created;
  final DateTime? started, finished;
  final int scanned, total, success, failed, skipped, pending, directoryErrors;
  final bool enumerated;
  final String? current, error;

  bool get active => status.active;
  bool get terminal => status.terminal;
  int get processed => success + failed + skipped + pending;
  double? get progress {
    if (status == ScrapeStatus.scanning ||
        status == ScrapeStatus.queued ||
        (!enumerated &&
            (status == ScrapeStatus.paused ||
                status == ScrapeStatus.interrupted ||
                status == ScrapeStatus.cancelled ||
                status == ScrapeStatus.failed)) ||
        total == 0) {
      return null;
    }
    return (processed / total).clamp(0.0, 1.0);
  }
}

final class ScrapeResult {
  const ScrapeResult({
    required this.taskId,
    required this.path,
    required this.kind,
    this.itemId,
    this.error,
    this.locked = false,
    this.directory = false,
  });
  final String taskId, path;
  final ResultKind kind;
  final String? itemId, error;
  final bool locked, directory;
}
