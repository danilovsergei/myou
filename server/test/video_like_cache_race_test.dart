import 'dart:async';
import 'dart:convert';

import 'package:myou_server/related_videos_fetcher.dart';
import 'package:test/test.dart';

class _StaticCookies implements YouTubeCookieProvider {
  @override
  Future<YouTubeCookieSnapshot?> getCookies() async =>
      YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sapi123');
}

Map<String, dynamic> _nextWithLike(String status, String count) => {
      'responseContext': {
        'serviceTrackingParams': [
          {
            'service': 'GFEEDBACK',
            'params': [
              {'key': 'logged_in', 'value': '1'},
            ],
          },
        ],
      },
      'contents': {
        'twoColumnWatchNextResults': {
          'results': {
            'results': {
              'contents': [
                {
                  'videoPrimaryInfoRenderer': {
                    'videoActions': {
                      'menuRenderer': {
                        'topLevelButtons': [
                          {
                            'segmentedLikeDislikeButtonViewModel': {
                              'likeButtonViewModel': {
                                'likeButtonViewModel': {
                                  'toggleButtonViewModel': {
                                    'toggleButtonViewModel': {
                                      'defaultButtonViewModel': {
                                        'buttonViewModel': {'title': count},
                                      },
                                      'toggledButtonViewModel': {
                                        'buttonViewModel': {'title': count},
                                      },
                                    },
                                  },
                                  'likeStatusEntity': {'likeStatus': status},
                                },
                              },
                            },
                          },
                        ],
                      },
                    },
                  },
                },
              ],
            },
          },
        },
      },
    };

void main() {
  test('stale in-flight fetchRelatedVideos /next does not overwrite newer setVideoLikeStatus cache', () async {
    final slowNext = Completer<({int statusCode, String body})>();
    var nextCall = 0;

    final fetcher = InnertubeRelatedVideosFetcher(
      cookieProvider: _StaticCookies(),
      transportOverride: (uri, headers, body) async {
        if (uri.path.endsWith('/next')) {
          nextCall++;
          if (nextCall == 1) {
            // Fast initial GET /like returns INDIFFERENT.
            return (statusCode: 200, body: jsonEncode(_nextWithLike('INDIFFERENT', '50')));
          }
          // Concurrent fetchRelatedVideos /next hangs until after mutation!
          return slowNext.future;
        }
        return (statusCode: 200, body: ''); // non-JSON empty 200 must succeed too
      },
    );
    addTearDown(fetcher.close);

    final initial = await fetcher.fetchVideoLikeStatus('vidRace');
    expect(initial.status, 'none');

    // Start slow fetchRelatedVideos /next concurrently with setVideoLikeStatus.
    final relatedFuture = fetcher.fetchRelatedVideos('vidRace');
    await fetcher.setVideoLikeStatus('vidRace', 'like');
    expect((await fetcher.fetchVideoLikeStatus('vidRace')).status, 'like');

    // Resolve slow pre-mutation /next response -> must NOT overwrite cached 'like'!
    slowNext.complete((statusCode: 200, body: jsonEncode(_nextWithLike('INDIFFERENT', '50'))));
    await relatedFuture;

    expect((await fetcher.fetchVideoLikeStatus('vidRace')).status, 'like');
  });
}
