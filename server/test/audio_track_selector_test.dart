import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/audio_track_selector.dart';
import 'package:test/test.dart';

void main() {
  group('AudioTrackSelector.selectAudioTracks', () {
    test('orders original first, descriptive last, and prefers non-drc VOD itag 140', () {
      final formats = <Map<String, dynamic>>[
        {
          'format_id': '140-drc',
          'language': 'en',
          'format_note': 'English original (default), medium',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'url': 'https://example.com/en-drc',
          'abr': 130.0,
        },
        {
          'format_id': '140-en',
          'language': 'en',
          'format_note': 'English original (default), medium',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'url': 'https://example.com/en',
          'abr': 128.0,
        },
        {
          'format_id': '140-en-desc',
          'language': 'en',
          'format_note': 'English (Descriptive), medium',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'url': 'https://example.com/en-desc',
          'abr': 128.0,
        },
        {
          'format_id': '140-es',
          'language': 'es',
          'format_note': 'Spanish, medium',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'url': 'https://example.com/es',
          'abr': 128.0,
        },
      ];

      final tracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: 'vid1',
        baseUrl: 'http://127.0.0.1:8090',
        preferHls: false,
        manifestLanguage: 'en',
      );

      expect(tracks.map((t) => t.formatId).toList(), ['140-en', '140-es', '140-en-desc']);
      expect(tracks.first.isOriginal, isTrue);
      expect(tracks.last.label, contains('(Descriptive)'));
      expect(tracks.first.url, 'http://127.0.0.1:8090/stream/vid1?itag=140-en');
    });

    test('filters unplayable formats, keeps DRC-only fallback, and URL-encodes format_id', () {
      final formats = <Map<String, dynamic>>[
        {'format_id': '137', 'vcodec': 'avc1', 'acodec': 'none', 'url': 'https://x/v'},
        {'format_id': 'sb0', 'vcodec': 'none', 'acodec': 'mp4a', 'url': 'https://x/sb'},
        {'format_id': '140-empty', 'vcodec': 'none', 'acodec': 'mp4a', 'url': ''},
        {'format_id': '140-noaudio', 'vcodec': 'none', 'acodec': 'none', 'url': 'https://x/na'},
        {
          'format_id': '140-drc+1',
          'language': 'en-US',
          'format_note': 'medium',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'url': 'https://example.com/en-drc',
        },
      ];

      final tracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: 'vid2',
        baseUrl: 'http://127.0.0.1:8090',
        preferHls: false,
        manifestLanguage: 'en',
      );

      expect(tracks, hasLength(1));
      expect(tracks.single.formatId, '140-drc+1');
      expect(tracks.single.isOriginal, isTrue);
      expect(tracks.single.label, 'en-US');
      expect(tracks.single.url, 'http://127.0.0.1:8090/stream/vid2?itag=140-drc%2B1');
    });

    test('prefers live HLS audio itag 234 over 233 when preferHls is true', () {
      final formats = <Map<String, dynamic>>[
        {
          'format_id': '140',
          'language': 'en',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'protocol': 'https',
          'url': 'https://example.com/140',
        },
        {
          'format_id': '233',
          'language': 'en',
          'vcodec': 'none',
          'acodec': 'none',
          'protocol': 'm3u8_native',
          'url': 'https://manifest.googlevideo.com/233.m3u8',
        },
        {
          'format_id': '234',
          'language': 'en',
          'vcodec': 'none',
          'acodec': 'none',
          'protocol': 'm3u8_native',
          'url': 'https://manifest.googlevideo.com/234.m3u8',
        },
      ];

      final tracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: 'live1',
        baseUrl: 'http://127.0.0.1:8090',
        preferHls: true,
        manifestLanguage: 'en',
      );

      expect(tracks, hasLength(1));
      expect(tracks.single.formatId, '234');
      expect(tracks.single.url, 'http://127.0.0.1:8090/hls/live1/234.m3u8');
    });

    test('strips parenthesized (original)/(descriptive) without empty parens and prefers (default)',
        () {
      final formats = <Map<String, dynamic>>[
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
      ];

      final tracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: 'parens_default',
        baseUrl: 'http://localhost:8090',
        preferHls: false,
        manifestLanguage: '',
      );

      expect(tracks.map((t) => t.formatId).toList(), ['140-1', '140-0', '140-2']);
      expect(tracks[0].label, 'Russian');
      expect(tracks[2].label, 'French (Descriptive)');
      expect(tracks[2].label, isNot(contains('()')));
    });

    test('ranks explicit original ahead of itag 140, prefers non-HLS in VOD, and cleans comma tags',
        () {
      final formats = <Map<String, dynamic>>[
        {
          'format_id': '140-dub',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'abr': 128.0,
          'language': 'en',
          'format_note': 'English, medium',
          'protocol': 'https',
          'url': 'https://example.com/140-dub',
        },
        {
          'format_id': '251-orig',
          'vcodec': 'none',
          'acodec': 'opus',
          'abr': 120.0,
          'language': 'en',
          'format_note': 'English (Original, default), medium',
          'protocol': 'https',
          'url': 'https://example.com/251-orig',
        },
        {
          'format_id': '140-hls',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'abr': 130.0,
          'language': 'es',
          'format_note': 'Spanish, medium',
          'protocol': 'm3u8_native',
          'url': 'https://manifest.googlevideo.com/es.m3u8',
        },
        {
          'format_id': '251-vod',
          'vcodec': 'none',
          'acodec': 'opus',
          'abr': 120.0,
          'language': 'es',
          'format_note': 'Spanish, medium',
          'protocol': 'https',
          'url': 'https://example.com/es-vod',
        },
      ];

      final tracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: 'rank_vod',
        baseUrl: 'http://127.0.0.1:8090',
        preferHls: false,
        manifestLanguage: '',
      );

      expect(tracks.map((t) => t.formatId).toList(), ['251-orig', '251-vod']);
      expect(tracks[0].label, 'English');
      expect(tracks[0].isOriginal, isTrue);
      expect(tracks[1].url, 'http://127.0.0.1:8090/stream/rank_vod?itag=251-vod');
    });

    test('preferHls prefers non-234/233 HLS over DASH 140 and cleans mid-paren qualifiers', () {
      final tracks = AudioTrackSelector.selectAudioTracks(
        [
          {
            'format_id': '140',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 128.0,
            'language': 'en',
            'format_note': 'English (US, Original, DRC), medium',
            'protocol': 'https',
            'url': 'https://example.com/140',
          },
          {
            'format_id': '999',
            'vcodec': 'none',
            'acodec': 'mp4a.40.2',
            'abr': 120.0,
            'language': 'en',
            'format_note': 'English (Original Audio), medium',
            'protocol': 'm3u8_native',
            'url': 'https://manifest.googlevideo.com/999.m3u8',
          },
        ],
        videoId: 'hls_pref',
        baseUrl: 'http://127.0.0.1:8090',
        preferHls: true,
        manifestLanguage: 'en',
      );
      expect(tracks.single.formatId, '999');
      expect(tracks.single.label, 'English');
      expect(tracks.single.label, isNot(contains(', ,')));
    });

    test('strips default, medium, original, and descriptive tokens inside parens and dashes', () {
      List<AudioTrackOption> select(String note) => AudioTrackSelector.selectAudioTracks(
            [
              {
                'format_id': '140',
                'vcodec': 'none',
                'acodec': 'mp4a.40.2',
                'abr': 128.0,
                'language': 'en',
                'format_note': note,
                'protocol': 'https',
                'url': 'https://example.com/140',
              },
            ],
            videoId: 'label_clean',
            baseUrl: 'http://127.0.0.1:8090',
            preferHls: false,
            manifestLanguage: 'en',
          );

      expect(select('English (US, default)').single.label, 'English (US)');
      expect(select('English (default, US)').single.label, 'English (US)');
      expect(
          select('English (original, medium, descriptive)').single.label, 'English (Descriptive)');
      expect(select('English - original (US)').single.label, 'English (US)');
      expect(select('English - original').single.label, 'English');
      expect(select('English - US').single.label, 'English - US');
      expect(select('Low German (low)').single.label, 'Low German');
      expect(select('English (medium, original)').single.label, 'English');
      expect(select('English - High Quality').single.label, 'English - High Quality');
      expect(select('English (audio description)').single.label, 'English (audio description)');
      expect(select('medium').single.label, 'en');
    });
  });
}
