import 'package:myou_server/models.dart';
import 'package:myou_server/ytdlp_runner.dart';

/// Shared configurable [YtDlpRunner] fake for server unit/integration tests.
class FakeYtDlpRunner implements YtDlpRunner {
  Future<List<RecommendedVideo>> Function(int limit)? onFetchRecommendations;
  Future<Map<String, dynamic>> Function(String videoId)? onExtractManifest;

  FakeYtDlpRunner({
    this.onFetchRecommendations,
    this.onExtractManifest,
  });

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    if (onFetchRecommendations != null) {
      return onFetchRecommendations!(limit);
    }
    return const [];
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    if (onExtractManifest != null) {
      return onExtractManifest!(videoId);
    }
    return {'id': videoId, 'title': 'Stub Video', 'formats': const []};
  }
}
