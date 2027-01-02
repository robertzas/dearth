import 'package:dearth_integrations/dearth_integrations.dart';

import '../auth.dart';
import '../backups.dart';
import '../blobs.dart';
import '../config.dart';
import '../connections.dart';
import '../home_assistant.dart';
import '../integrations.dart';
import '../jobs/google_job.dart';
import '../jobs/scheduler.dart';
import '../jobs/update_job.dart';
import '../kernel.dart';
import '../recipes_service.dart';
import '../storage.dart';

/// Everything a route handler may need.
class HubContext {
  HubContext({
    required this.config,
    required this.kernel,
    required this.auth,
    required this.connections,
    required this.blobs,
    required this.backups,
    required this.integrations,
    required this.recipes,
    required this.scheduler,
    required this.jobs,
    required this.google,
    required this.updates,
    required this.fetcher,
    required this.publicFetcher,
    required this.vault,
    required this.homeAssistant,
    UploadQuota? uploadQuota,
  })  : uploadQuota = uploadQuota ?? UploadQuota(),
        startedMs = DateTime.now().millisecondsSinceEpoch;

  final HubConfig config;
  final HubKernel kernel;
  final HubAuth auth;
  final ConnectionHub connections;
  final BlobStore blobs;
  final HubBackups backups;
  final Integrations integrations;
  final RecipeService recipes;
  final Scheduler scheduler;
  final JobStore jobs;
  final GoogleCalendarJob google;
  final HubUpdateJob updates;
  final Fetcher fetcher;

  /// For URLs a device names (image proxy, recipe import): public internet
  /// only, capped bodies (see PublicOnlyClient).
  final Fetcher publicFetcher;
  final SecretVault vault;
  final HomeAssistantService homeAssistant;
  final UploadQuota uploadQuota;
  final int startedMs;

  /// Pending OAuth flows by state (expire after 15 minutes).
  final Map<String, Map<String, Object?>> oauthStates = {};
}
