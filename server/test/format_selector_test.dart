import 'package:myou_server/format_selector.dart';
import 'package:myou_server/models.dart';
import 'package:test/test.dart';

void main() {
  group('FormatSelector.selectStreams', () {
    test('picks best codec per height (avc1 > vp9 > av01) and prefers direct https over m3u8 for VOD', () {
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
            'format_id': '301',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/api/manifest/hls_variant/1080.m3u8',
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
        videoId: 'abc12345678',
        manifest: manifest,
        baseUrl: 'http://192.168.31.49:8090',
      );

      expect(resolved.youtubeId, 'abc12345678');
      expect(resolved.isLive, isFalse);
      expect(resolved.durationSeconds, 185);
      expect(resolved.videoStreams.length, 2);
      expect(resolved.videoStreams[0].height, 1080);
      expect(resolved.videoStreams[0].hasAudio, isFalse);
      expect(
        resolved.videoStreams[0].url,
        'http://192.168.31.49:8090/stream/abc12345678?itag=137',
      );
      expect(resolved.videoStreams[1].height, 720);
      expect(resolved.videoStreams[1].hasAudio, isFalse);
      expect(
        resolved.videoStreams[1].url,
        'http://192.168.31.49:8090/stream/abc12345678?itag=136',
      );
      expect(
        resolved.audioUrl,
        'http://192.168.31.49:8090/stream/abc12345678?itag=140',
      );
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
        baseUrl: 'http://10.0.0.5:8090',
      );

      expect(resolved.isLive, isTrue);
      expect(resolved.videoStreams.single.url, 'http://10.0.0.5:8090/hls/live123/96.m3u8');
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
        baseUrl: 'http://10.0.0.5:8090',
      );

      expect(resolved.videoStreams.single.url, 'http://10.0.0.5:8090/hls/hls_sep/312.m3u8');
      expect(resolved.audioUrl, 'http://10.0.0.5:8090/hls/hls_sep/234.m3u8');
    });
  });

  group('FormatSelector.parseRecommendationsNdjson', () {
    test('parses valid NDJSON, skips invalid lines/entries, picks largest thumbnail, formats duration', () {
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
    test('selects original Russian audio over higher-bitrate Spanish/English dubs and deduplicates audioTracks', () {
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
          {
            'format_id': '140-drc',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'ru',
            'language_preference': 10,
            'format_note': 'Russian original, medium, DRC',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-drc',
          },
          {
            'format_id': '140-0',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'es-US',
            'language_preference': -1,
            'format_note': 'Spanish (US), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-0',
          },
          {
            'format_id': '140-1',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'en-US',
            'language_preference': -1,
            'format_note': 'English (US), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-1',
          },
          {
            'format_id': '140-2',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'en-US',
            'language_preference': 5,
            'format_note': 'English (US) (default), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-2',
          },
          {
            'format_id': '140-3',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'ru',
            'language_preference': 10,
            'format_note': 'Russian original, medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-3',
          },
          {
            'format_id': '140-4',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.481,
            'language': 'ru',
            'language_preference': 10,
            'format_note': 'Russian original (default), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-4',
          },
          {
            'format_id': '251-1',
            'vcodec': 'none',
            'acodec': 'opus',
            'abr': 142.621,
            'language': 'es-US',
            'language_preference': -1,
            'format_note': 'Spanish (US), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/251-1',
          },
          {
            'format_id': '251-4',
            'vcodec': 'none',
            'acodec': 'opus',
            'abr': 118.232,
            'language': 'ru',
            'language_preference': 10,
            'format_note': 'Russian original (default), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/251-4',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: '_qiwIU7-lR4',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioUrl, 'http://localhost:8090/stream/_qiwIU7-lR4?itag=140-4');
      expect(resolved.audioTracks.length, 3);

      expect(resolved.audioTracks[0].formatId, '140-4');
      expect(resolved.audioTracks[0].language, 'ru');
      expect(resolved.audioTracks[0].label, 'Russian');
      expect(resolved.audioTracks[0].isOriginal, isTrue);
      expect(resolved.audioTracks[0].url, 'http://localhost:8090/stream/_qiwIU7-lR4?itag=140-4');

      expect(resolved.audioTracks[1].formatId, '140-2');
      expect(resolved.audioTracks[1].language, 'en-US');
      expect(resolved.audioTracks[1].label, 'English (US)');
      expect(resolved.audioTracks[1].isOriginal, isFalse);

      expect(resolved.audioTracks[2].formatId, '140-0');
      expect(resolved.audioTracks[2].language, 'es-US');
      expect(resolved.audioTracks[2].label, 'Spanish (US)');
      expect(resolved.audioTracks[2].isOriginal, isFalse);

      final jsonTracks = resolved.toJson()['audioTracks'] as List<dynamic>;
      expect(jsonTracks.length, 3);
      expect((jsonTracks.first as Map<String, dynamic>)['formatId'], '140-4');
      expect((jsonTracks.first as Map<String, dynamic>)['isOriginal'], isTrue);
    });

    test('falls back to manifest language (primary subtag match) when format_note lacks original and language_preference is absent', () {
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

    test('includes multi-language HLS/live audio with suffixed itags and acodec=none', () {
      final manifest = <String, dynamic>{
        'id': 'live_multi',
        'is_live': true,
        'language': 'ru',
        'formats': [
          {
            'format_id': '312',
            'height': 1080,
            'vcodec': 'avc1.640028',
            'acodec': 'none',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/312.m3u8',
          },
          {
            'format_id': '234-0',
            'vcodec': 'none',
            'acodec': 'none',
            'language': 'en-US',
            'format_note': 'English (US)',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/234-0.m3u8',
          },
          {
            'format_id': '234-1',
            'vcodec': 'none',
            'acodec': 'none',
            'language': 'ru',
            'format_note': 'Russian (original)',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/234-1.m3u8',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'live_multi',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioTracks.length, 2);
      expect(resolved.audioTracks[0].formatId, '234-1');
      expect(resolved.audioTracks[0].label, 'Russian');
      expect(resolved.audioTracks[0].isOriginal, isTrue);
      expect(resolved.audioTracks[0].url, 'http://localhost:8090/hls/live_multi/234-1.m3u8');
      expect(resolved.audioTracks[1].formatId, '234-0');
    });

    test('strips parenthesized (original) and (descriptive) without leaving empty parens and prefers (default) when metadata is missing', () {
      final manifest = <String, dynamic>{
        'id': 'parens_default',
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
            'format_note': 'English (US), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-0',
          },
          {
            'format_id': '140-1',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'ru',
            'format_note': 'Russian (default), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-1',
          },
          {
            'format_id': '140-2',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 129.0,
            'language': 'fr',
            'format_note': 'French (descriptive), medium',
            'protocol': 'https',
            'url': 'https://rr1.googlevideo.com/140-2',
          },
        ],
      };

      final resolved = FormatSelector.selectStreams(
        videoId: 'parens_default',
        manifest: manifest,
        baseUrl: 'http://localhost:8090',
      );

      expect(resolved.audioTracks.length, 3);
      expect(resolved.audioTracks[0].formatId, '140-1');
      expect(resolved.audioTracks[0].label, 'Russian');
      expect(resolved.audioTracks[1].formatId, '140-0');
      expect(resolved.audioTracks[2].formatId, '140-2');
      expect(resolved.audioTracks[2].label, 'French (Descriptive)');
      expect(resolved.audioTracks[2].label, isNot(contains('()')));
    });
  });
}
