import 'dart:convert';

import 'package:myou_server/format_selector.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('FormatSelector.selectStreams', () {
    test('picks best codec per height (avc1 > vp9 > av01) and skips storyboards', () {
      final manifest = <String, dynamic>{
        'id': 'abc12345678',
        'is_live': false,
        'duration': 185,
        'formats': [
          {
            'format_id': 'sb0',
            'height': 180,
            'vcodec': 'none',
            'acodec': 'none',
            'url': 'https://i.ytimg.com/sb.jpg',
          },
          {
            'format_id': '399',
            'height': 1080,
            'vcodec': 'av01.0.08M.08',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=399',
          },
          {
            'format_id': '248',
            'height': 1080,
            'vcodec': 'vp9',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=248',
          },
          {
            'format_id': '137',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=137',
          },
          {
            'format_id': '247',
            'height': 720,
            'vcodec': 'vp9',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=247',
          },
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=136',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'abc12345678',
        manifest: manifest,
        baseUrl: 'http://127.0.0.1:8090',
      );

      expect(resolved.youtubeId, 'abc12345678');
      expect(resolved.isLive, isFalse);
      expect(resolved.durationSeconds, 185);
      expect(resolved.videoStreams.map((s) => (s.height, s.formatId)).toList(), [
        (1080, '137'),
        (720, '136'),
      ]);
      expect(resolved.videoStreams.every((s) => !s.hasAudio), isTrue);
      expect(resolved.videoStreams[0].url, 'http://127.0.0.1:8090/stream/abc12345678?itag=137');
    });

    test('prefers direct https over m3u8 and non-drc AAC 140 over opus for VOD', () {
      final manifest = <String, dynamic>{
        'id': 'vod12345678',
        'is_live': false,
        'duration': 185,
        'formats': [
          {
            'format_id': '137',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=137',
          },
          {
            'format_id': '301',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/api/manifest/hls_variant/1080.m3u8',
          },
          {
            'format_id': '140-drc',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=140-drc',
          },
          {
            'format_id': '251',
            'vcodec': 'none',
            'acodec': 'opus',
            'abr': 140.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=251',
          },
          {
            'format_id': '140',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'vod12345678',
        manifest: manifest,
        baseUrl: 'http://127.0.0.1:8090',
      );

      expect(resolved.videoStreams.single.url, 'http://127.0.0.1:8090/stream/vod12345678?itag=137');
      expect(resolved.audioUrl, 'http://127.0.0.1:8090/stream/vod12345678?itag=140');
    });

    test('still populates audioUrl when top stream is muxed but lower stream is video-only', () {
      final manifest = <String, dynamic>{
        'id': 'mixed1234',
        'is_live': false,
        'formats': [
          {
            'format_id': '96',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'mp4a.40.2',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/96.m3u8',
          },
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/136',
          },
          {
            'format_id': '140',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'mixed1234',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.videoStreams[0].hasAudio, isTrue);
      expect(resolved.videoStreams[1].hasAudio, isFalse);
      expect(resolved.audioUrl, 'http://localhost:8090/stream/mixed1234?itag=140');
    });

    test('falls back to DRC audio when only DRC audio exists', () {
      final manifest = <String, dynamic>{
        'id': 'vid_drc',
        'formats': [
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/v',
          },
          {
            'format_id': '140-drc',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/a',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'vid_drc',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioUrl, 'http://localhost:8090/stream/vid_drc?itag=140-drc');
    });

    test('uses /hls/<id>/<itag>.m3u8 for HLS/live formats and omits audioUrl when muxed', () {
      final manifest = <String, dynamic>{
        'id': 'live123',
        'is_live': true,
        'formats': [
          {
            'format_id': '96',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'mp4a.40.2',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/api/manifest/hls_variant/96.m3u8',
          },
          {
            'format_id': '140',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/a',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'live123',
        manifest: manifest,
        baseUrl: 'http://192.0.2.5:8090',
      );

      expect(resolved.isLive, isTrue);
      expect(resolved.videoStreams.single.url, 'http://192.0.2.5:8090/hls/live123/96.m3u8');
      expect(resolved.audioUrl, isEmpty);
    });

    test('maps HLS video + separate HLS audio cleanly', () {
      final manifest = <String, dynamic>{
        'id': 'hls_sep',
        'is_live': true,
        'formats': [
          {
            'format_id': '312',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/v.m3u8',
          },
          {
            'format_id': '234',
            'vcodec': 'none',
            'acodec': 'none',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/a.m3u8',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'hls_sep',
        manifest: manifest,
        baseUrl: 'http://192.0.2.5:8090',
      );

      expect(resolved.videoStreams.single.url, 'http://192.0.2.5:8090/hls/hls_sep/312.m3u8');
      expect(resolved.audioUrl, 'http://192.0.2.5:8090/hls/hls_sep/234.m3u8');
    });
  });

  group('FormatSelector.parseRecommendationsNdjson', () {
    test(
        'parses valid NDJSON, skips invalid lines/entries, picks largest thumbnail, formats duration',
        () {
      const ndjson = '''
{"id": "Inip__dqm5Q", "title": "Short Clip", "channel": "Adam Bobrow Shorts", "duration": 49, "thumbnails": [{"url": "https://img/low.jpg", "width": 360}, {"url": "https://img/high.jpg", "width": 720}]}
not valid json
{"id": "", "title": "Missing ID"}
{"id": "jAsezbzmGc0", "title": "Longer Video", "uploader": "Channel Fallback", "duration": 3725}
''';

      final List<RecommendedVideo> videos = FormatSelector.parseRecommendationsNdjson(ndjson);

      expect(videos.length, 2);
      expect(videos[0].id, 'Inip__dqm5Q');
      expect(videos[0].title, 'Short Clip');
      expect(videos[0].channel, 'Adam Bobrow Shorts');
      expect(videos[0].durationSeconds, 49);
      expect(videos[0].durationText, '0:49');
      expect(videos[0].thumbnailUrl, 'https://img/high.jpg');

      expect(videos[1].id, 'jAsezbzmGc0');
      expect(videos[1].channel, 'Channel Fallback');
      expect(videos[1].durationSeconds, 3725);
      expect(videos[1].durationText, '1:02:05');
      expect(videos[1].thumbnailUrl, 'https://i.ytimg.com/vi/jAsezbzmGc0/hqdefault.jpg');
    });
  });

  group('FormatSelector multi-language audio tracks', () {
    Map<String, dynamic> audioFmt(
      String id,
      String lang,
      int pref,
      String note, {
      String acodec = 'mp4a.40.2',
      double abr = 129.481,
    }) =>
        {
          'format_id': id,
          'vcodec': 'none',
          'acodec': acodec,
          'abr': abr,
          'language': lang,
          'language_preference': pref,
          'format_note': note,
          'protocol': 'https',
          'url': 'https://rr1.googlevideo.com/$id',
        };

    test('selects original Russian audio over dubs and deduplicates audioTracks', () {
      final manifest = <String, dynamic>{
        'id': '_qiwIU7-lR4',
        'language': 'ru',
        'is_live': false,
        'duration': 600,
        'formats': [
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/136',
          },
          audioFmt('140-drc', 'ru', 10, 'Russian original, medium, DRC'),
          audioFmt('140-0', 'es-US', -1, 'Spanish (US), medium'),
          audioFmt('140-1', 'en-US', -1, 'English (US), medium'),
          audioFmt('140-2', 'en-US', 5, 'English (US) (default), medium'),
          audioFmt('140-3', 'ru', 10, 'Russian original, medium'),
          audioFmt('140-4', 'ru', 10, 'Russian original (default), medium'),
          audioFmt('251-1', 'es-US', -1, 'Spanish (US), medium', acodec: 'opus', abr: 142.621),
          audioFmt('251-4', 'ru', 10, 'Russian original (default), medium',
              acodec: 'opus', abr: 118.232),
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: '_qiwIU7-lR4',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioUrl, 'http://localhost:8090/stream/_qiwIU7-lR4?itag=140-4');
      expect(resolved.audioTracks.map((t) => t.formatId), ['140-4', '140-2', '140-0']);
      expect(resolved.audioTracks.map((t) => t.language), ['ru', 'en-US', 'es-US']);
      expect(resolved.audioTracks.map((t) => t.isOriginal), [true, false, false]);
      expect(resolved.audioTracks.first.label, 'Russian');

      final jsonTracks = resolved.toJson()['audioTracks'] as List<dynamic>;
      expect(jsonTracks.length, 3);
      expect((jsonTracks.first as Map<String, dynamic>)['formatId'], '140-4');
      expect((jsonTracks.first as Map<String, dynamic>)['isOriginal'], isTrue);
    });

    test(
        'falls back to manifest language (primary subtag match) when format_note lacks original and language_preference is absent',
        () {
      final manifest = <String, dynamic>{
        'id': 'langfallback',
        'language': 'ru',
        'formats': [
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/136',
          },
          {
            'format_id': '140-0',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'es-US',
            'format_note': 'Spanish (US), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-0',
          },
          {
            'format_id': '140-1',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'ru-RU',
            'format_note': 'Russian (Russia), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-1',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'langfallback',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioUrl, 'http://localhost:8090/stream/langfallback?itag=140-1');
      expect(resolved.audioTracks.length, 2);
      expect(resolved.audioTracks[0].language, 'ru-RU');
      expect(resolved.audioTracks[0].isOriginal, isTrue);
      expect(resolved.audioTracks[1].language, 'es-US');
      expect(resolved.audioTracks[1].isOriginal, isFalse);
    });

    test('keeps descriptive audio track separate from original track in same language', () {
      final manifest = <String, dynamic>{
        'id': 'desc_vid',
        'language': 'en-US',
        'formats': [
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/136',
          },
          {
            'format_id': '140-0',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'en-US',
            'language_preference': -1,
            'format_note': 'English (US) descriptive, medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-0',
          },
          {
            'format_id': '140-1',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'en-US',
            'language_preference': 10,
            'format_note': 'English (US) original, medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-1',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'desc_vid',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioUrl, 'http://localhost:8090/stream/desc_vid?itag=140-1');
      expect(resolved.audioTracks.length, 2);
      expect(resolved.audioTracks[0].formatId, '140-1');
      expect(resolved.audioTracks[0].label, 'English (US)');
      expect(resolved.audioTracks[0].isOriginal, isTrue);
      expect(resolved.audioTracks[1].formatId, '140-0');
      expect(resolved.audioTracks[1].label, 'English (US) (Descriptive)');
      expect(resolved.audioTracks[1].isOriginal, isFalse);
    });

    test('returns single audioTrack matching audioUrl when no language metadata is present', () {
      final manifest = <String, dynamic>{
        'id': 'single_lang',
        'formats': [
          {
            'format_id': '136',
            'height': 720,
            'vcodec': 'avc1.64001F',
            'acodec': 'none',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/136',
          },
          {
            'format_id': '140',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'format_note': 'medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'single_lang',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioTracks.length, 1);
      expect(resolved.audioTracks.single.formatId, '140');
      expect(resolved.audioTracks.single.label, 'Default');
      expect(resolved.audioTracks.single.url, resolved.audioUrl);
    });
  });

  group('FormatSelector metadata & NDJSON', () {
    test('extracts title, channel, channelId, description, and uploadDate', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'dQw4w9WgXcQ',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'title': 'Never Gonna Give You Up',
          'channel': 'Rick Astley',
          'channel_id': 'UCuAXFkgsw1L7xaCfnd5JJOw',
          'description': 'Official video description.',
          'upload_date': '20091025',
          'duration': 213,
          'formats': [
            {
              'format_id': '18',
              'height': 360,
              'vcodec': 'avc1.42001E',
              'acodec': 'mp4a.40.2',
              'protocol': 'https',
              'url': 'https://example.com/18',
            },
          ],
        },
      );

      expect(resolved.title, 'Never Gonna Give You Up');
      expect(resolved.channel, 'Rick Astley');
      expect(resolved.channelId, 'UCuAXFkgsw1L7xaCfnd5JJOw');
      expect(resolved.description, 'Official video description.');
      expect(resolved.uploadDate, '20091025');
    });

    test('parseRecommendationsNdjson includes channelId with uploader_id fallback', () {
      final ndjson = [
        jsonEncode({
          'id': 'v1',
          'title': 'First',
          'channel': 'Ch One',
          'channel_id': 'UC_ONE',
          'duration': 60,
        }),
        jsonEncode({
          'id': 'v2',
          'title': 'Second',
          'uploader': 'Ch Two',
          'uploader_id': '@ch_two',
          'duration': 90,
        }),
      ].join('\n');

      final list = FormatSelector.parseRecommendationsNdjson(ndjson);
      expect(list.length, 2);
      expect(list[0].channelId, 'UC_ONE');
      expect(list[1].channelId, '@ch_two');
    });
  });
}
