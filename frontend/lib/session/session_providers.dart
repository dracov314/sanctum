
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api/client.dart';

final sessionLogProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, campaignId) async {
  final data = await apiGet('/campaigns/$campaignId/log?current_only=true') as List;
  return data.cast<Map<String, dynamic>>();
});

final sessionStateProvider =
    FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, campaignId) async {
  return (await apiGet('/campaigns/$campaignId/session-state')) as Map<String, dynamic>;
});

/// POST a log entry then refresh the feed. `payload` gets `author_id` stamped
/// server-side (used for private-roll filtering + attribution).
Future<void> postSessionLog(
  WidgetRef ref,
  String campaignId,
  String kind,
  Map<String, dynamic> payload,
) async {
  await apiPost('/campaigns/$campaignId/log', {'kind': kind, 'payload': payload});
  ref.invalidate(sessionLogProvider(campaignId));
}
