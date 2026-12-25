// Shared Innertube and Atom XML fixture builders for server tests.

Map<String, dynamic> continuationItem(String token) => {
      'continuationItemRenderer': {
        'continuationEndpoint': {
          'continuationCommand': {'token': token},
        },
      },
    };

Map<String, dynamic> watchNextResponse(List<Map<String, dynamic>> items) => {
      'contents': {
        'twoColumnWatchNextResults': {
          'secondaryResults': {
            'secondaryResults': {
              'results': [
                {'relatedChipCloudRenderer': {}},
                {
                  'itemSectionRenderer': {'contents': items},
                },
              ],
            },
          },
        },
      },
    };

Map<String, dynamic> playlistVideoItem({
  required String videoId,
  required String title,
  String? channel,
  String? channelId,
  String? lengthText,
  String? lengthSeconds,
  String? views,
  String? uploaded,
  bool includeThumbnail = false,
}) =>
    {
      'playlistVideoRenderer': {
        'videoId': videoId,
        'title': {
          'runs': [
            {'text': title},
          ],
        },
        if (channel != null)
          'shortBylineText': {
            'runs': [
              {
                'text': channel,
                if (channelId != null)
                  'navigationEndpoint': {
                    'browseEndpoint': {'browseId': channelId},
                  },
              },
            ],
          },
        if (lengthText != null) 'lengthText': {'simpleText': lengthText},
        if (lengthSeconds != null) 'lengthSeconds': lengthSeconds,
        if (views != null || uploaded != null)
          'videoInfo': {
            'runs': [
              if (views != null) {'text': views},
              if (views != null && uploaded != null) {'text': ' • '},
              if (uploaded != null) {'text': uploaded},
            ],
          },
        if (includeThumbnail)
          'thumbnail': {
            'thumbnails': [
              {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg', 'width': 480},
            ],
          },
      },
    };

Map<String, dynamic> videoRendererItem({
  required String id,
  String title = 'Classic Video',
  String channel = 'Classic Channel',
  String channelId = 'UC_CL',
  String lengthText = '10:00',
  String? publishedTimeText = '2 days ago',
  bool includeThumbnail = true,
  int? percentDurationWatched,
  int? startTimeSeconds,
  bool useOwnerText = true,
}) =>
    {
      'videoRenderer': {
        'videoId': id,
        'title': {'simpleText': title},
        if (useOwnerText)
          'ownerText': {
            'runs': [
              {
                'text': channel,
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': channelId},
                },
              },
            ],
          }
        else
          'shortBylineText': {
            'runs': [
              {
                'text': channel,
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': channelId},
                },
              },
            ],
          },
        'lengthText': {'simpleText': lengthText},
        if (publishedTimeText != null) 'publishedTimeText': {'simpleText': publishedTimeText},
        if (includeThumbnail)
          'thumbnail': {
            'thumbnails': [
              {'url': 'https://i.ytimg.com/vi/$id/hqdefault.jpg', 'width': 480},
            ],
          },
        if (percentDurationWatched != null)
          'thumbnailOverlays': [
            {
              'thumbnailOverlayResumePlaybackRenderer': {
                'percentDurationWatched': percentDurationWatched,
              },
            },
          ],
        if (startTimeSeconds != null)
          'navigationEndpoint': {
            'watchEndpoint': {'startTimeSeconds': startTimeSeconds},
          },
      },
    };

Map<String, dynamic> lockupVideoItem({
  required String videoId,
  required String title,
  String channel = 'Channel',
  String channelId = 'UC123',
  String contentType = 'LOCKUP_CONTENT_TYPE_VIDEO',
  String duration = '12:34',
  String? badgeText,
  bool includeBadge = true,
  String? badgeStyle,
  String? uploaded = '2 hours ago',
  String? views = '10K views',
  List<Map<String, dynamic>>? sources,
  List<Map<String, dynamic>>? menuItems,
  int? startPercent,
  int? startTimeSeconds,
  int? itemPlaybackStartTimeSeconds,
  bool includeChannelBrowseEndpoint = true,
}) {
  final effectiveBadge = badgeText ?? duration;
  return {
    'lockupViewModel': {
      'contentId': videoId,
      'contentType': contentType,
      'contentImage': {
        'thumbnailViewModel': {
          'image': {
            'sources': sources ??
                [
                  {'url': 'https://i.ytimg.com/vi/$videoId/hq720.jpg', 'width': 720, 'height': 404},
                ],
          },
          if (includeBadge || startPercent != null)
            'overlays': [
              {
                'thumbnailBottomOverlayViewModel': {
                  if (startPercent != null)
                    'progressBar': {
                      'thumbnailOverlayProgressBarViewModel': {'startPercent': startPercent},
                    },
                  if (includeBadge)
                    'badges': [
                      {
                        'thumbnailBadgeViewModel': {
                          'text': effectiveBadge,
                          if (badgeStyle != null) 'badgeStyle': badgeStyle,
                        },
                      },
                    ],
                },
              },
            ],
        },
      },
      'metadata': {
        'lockupMetadataViewModel': {
          'title': {'content': title},
          if (includeChannelBrowseEndpoint)
            'image': {
              'decoratedAvatarViewModel': {
                'rendererContext': {
                  'commandContext': {
                    'onTap': {
                      'innertubeCommand': {
                        'browseEndpoint': {'browseId': channelId},
                      },
                    },
                  },
                },
              },
            },
          'metadata': {
            'contentMetadataViewModel': {
              'metadataRows': [
                {
                  'metadataParts': [
                    {
                      'text': {'content': channel}
                    },
                  ],
                },
                if (views != null || uploaded != null)
                  {
                    'metadataParts': [
                      if (views != null)
                        {
                          'text': {'content': views}
                        },
                      if (uploaded != null)
                        {
                          'text': {'content': uploaded}
                        },
                    ],
                  },
              ],
            },
          },
          if (menuItems != null)
            'menuButton': {
              'buttonViewModel': {
                'onTap': {
                  'innertubeCommand': {
                    'showSheetCommand': {
                      'panelLoadingStrategy': {
                        'inlineContent': {
                          'sheetViewModel': {
                            'content': {
                              'listViewModel': {
                                'listItems': menuItems,
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                },
              },
            },
        },
      },
      if (startTimeSeconds != null)
        'rendererContext': {
          'commandContext': {
            'onTap': {
              'innertubeCommand': {
                'watchEndpoint': {'startTimeSeconds': startTimeSeconds},
              },
            },
          },
        },
      if (itemPlaybackStartTimeSeconds != null)
        'itemPlayback': {
          'inlinePlayerData': {
            'onSelect': {
              'innertubeCommand': {
                'watchEndpoint': {'startTimeSeconds': itemPlaybackStartTimeSeconds},
              },
            },
          },
        },
    },
  };
}

Map<String, dynamic> lockupPlaylistItem({
  required String playlistId,
  required String title,
  String countText = '12 videos',
  List<Map<String, dynamic>>? metadataRows,
  String thumbUrl = 'https://i.ytimg.com/vi/p1/hqdefault.jpg',
}) {
  return {
    'lockupViewModel': {
      'contentId': playlistId,
      'contentType': 'LOCKUP_CONTENT_TYPE_PLAYLIST',
      'contentImage': {
        'collectionThumbnailViewModel': {
          'primaryThumbnail': {
            'thumbnailViewModel': {
              'image': {
                'sources': [
                  {'url': thumbUrl, 'width': 480, 'height': 270},
                ],
              },
              'overlays': [
                {
                  'thumbnailOverlayBadgeViewModel': {
                    'thumbnailBadges': [
                      {
                        'thumbnailBadgeViewModel': {'text': countText},
                      },
                    ],
                  },
                },
              ],
            },
          },
        },
      },
      'metadata': {
        'lockupMetadataViewModel': {
          'title': {'content': title},
          'metadata': {
            'contentMetadataViewModel': {
              'metadataRows': metadataRows ??
                  [
                    {
                      'metadataParts': [
                        {
                          'text': {'content': 'Private'}
                        },
                        {
                          'text': {'content': 'Playlist'}
                        },
                      ],
                    },
                    {
                      'metadataParts': [
                        {
                          'text': {'content': 'Updated today'}
                        },
                      ],
                    },
                    {
                      'metadataParts': [
                        {
                          'text': {'content': 'View full playlist'}
                        },
                      ],
                    },
                  ],
            },
          },
        },
      },
    },
  };
}

String atomFeedXml(
  List<({String id, String published, String? href, String? title})> entries,
) {
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
        '<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">');
  for (final e in entries) {
    final linkHref = e.href ?? 'https://www.youtube.com/watch?v=${e.id}';
    final entryTitle = e.title ?? e.id;
    buffer
      ..writeln('  <entry>')
      ..writeln('    <yt:videoId>${e.id}</yt:videoId>')
      ..writeln('    <title>$entryTitle</title>')
      ..writeln('    <link rel="alternate" href="$linkHref"/>')
      ..writeln('    <published>${e.published}</published>')
      ..writeln('  </entry>');
  }
  buffer.writeln('</feed>');
  return buffer.toString();
}

Map<String, dynamic> loggedInResponseContext(
  String loggedIn, {
  String? service,
}) =>
    {
      'responseContext': {
        'serviceTrackingParams': [
          {
            if (service != null) 'service': service,
            'params': [
              {'key': 'logged_in', 'value': loggedIn},
            ],
          },
        ],
      },
    };

Map<String, dynamic> browseGridResponse(
  List<Map<String, dynamic>> items, {
  String? loggedIn,
  String? continuationToken,
}) =>
    {
      if (loggedIn != null) ...loggedInResponseContext(loggedIn),
      'contents': {
        'twoColumnBrowseResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'selected': true,
                'content': {
                  'richGridRenderer': {
                    'contents': [
                      ...items,
                      if (continuationToken != null) continuationItem(continuationToken),
                    ],
                  },
                },
              },
            },
          ],
        },
      },
    };

Map<String, dynamic> browseSectionResponse(
  List<Map<String, dynamic>> sections, {
  String? loggedIn,
  Map<String, dynamic>? header,
  Map<String, dynamic>? sectionHeader,
}) =>
    {
      if (loggedIn != null) ...loggedInResponseContext(loggedIn),
      if (header != null) 'header': header,
      'contents': {
        'twoColumnBrowseResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'selected': true,
                'content': {
                  'sectionListRenderer': {
                    if (sectionHeader != null) 'header': sectionHeader,
                    'contents': sections,
                  },
                },
              },
            },
          ],
        },
      },
    };
