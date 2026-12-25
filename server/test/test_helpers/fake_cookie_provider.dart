import 'package:myou_server/innertube_auth.dart';

/// Shared configurable [YouTubeCookieProvider] fake for server tests.
class FakeCookieProvider implements YouTubeCookieProvider {
  YouTubeCookieSnapshot? snapshot;

  FakeCookieProvider([this.snapshot]);

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async => snapshot;
}

/// Shared configurable [RefreshableYouTubeCookieProvider] fake for server tests.
class FakeRefreshableCookieProvider implements RefreshableYouTubeCookieProvider {
  YouTubeCookieSnapshot? current;
  YouTubeCookieSnapshot? refreshed;
  int refreshCalls = 0;
  final List<YouTubeCookieSnapshot?> staleSeen = [];
  final bool preserveCurrentWhenRefreshedNull;

  FakeRefreshableCookieProvider({
    this.current,
    this.refreshed,
    this.preserveCurrentWhenRefreshedNull = false,
  });

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async => current;

  @override
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot}) async {
    refreshCalls++;
    staleSeen.add(staleSnapshot);
    final next = refreshed;
    if (next != null || !preserveCurrentWhenRefreshedNull) {
      current = next;
    }
    return next;
  }
}
