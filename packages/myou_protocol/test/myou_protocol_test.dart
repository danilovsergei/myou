import 'package:myou_protocol/myou_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('myou_protocol DTO round-trips and helpers', () {
    test('RecommendedVideo round-trips JSON and computes resume position', () {
      const video = RecommendedVideo(
        id: 'vid1',
        title: 'Demo',
        channel: 'Chan',
        channelId: 'UC123',
        thumbnailUrl: 'https://i.ytimg.com/vi/vid1/hqdefault.jpg',
        durationSeconds: 120,
        durationText: '2:00',
        watchedPercent: 50,
        resumePositionSeconds: 60,
        canMarkNotInterested: true,
        canDontRecommendChannel: true,
      );
      final parsed = RecommendedVideo.fromJson(video.toJson());
      expect(parsed.id, 'vid1');
      expect(parsed.channelId, 'UC123');
      expect(parsed.effectiveResumePosition, const Duration(seconds: 60));
      expect(parsed.canMarkNotInterested, isTrue);
      expect(parsed.canDontRecommendChannel, isTrue);
    });

    test('RecommendedVideo clamps progress and handles live, null duration, and negatives', () {
      const video = RecommendedVideo(
        id: 'vid1',
        title: 'Demo',
        channel: 'Chan',
        channelId: 'UC123',
        thumbnailUrl: 'https://i.ytimg.com/vi/vid1/hqdefault.jpg',
        durationSeconds: 120,
        durationText: '2:00',
      );
      final clamped = RecommendedVideo.fromJson({
        ...video.toJson(),
        'watchedPercent': 140,
        'resumePositionSeconds': 118,
      });
      expect(clamped.watchedPercent, 100);
      expect(clamped.effectiveResumePosition, isNull);

      expect(
          video
              .withWatchProgress(resumePositionSeconds: 30, watchedPercent: 25)
              .resumePositionSeconds,
          30);
      const liveVideo = RecommendedVideo(
        id: 'l1',
        title: 'Live',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: 'LIVE',
        isLive: true,
      );
      expect(
        liveVideo.withWatchProgress(resumePositionSeconds: 30, watchedPercent: 50).watchedPercent,
        isNull,
      );
      expect(
        const RecommendedVideo(
          id: 'nodur',
          title: 'NoDur',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: null,
          durationText: '',
          resumePositionSeconds: 75,
        ).effectiveResumePosition,
        const Duration(seconds: 75),
      );
      final zeroed = RecommendedVideo.fromJson({
        ...video.toJson(),
        'watchedPercent': 0,
        'resumePositionSeconds': -5,
      });
      expect(zeroed.watchedPercent, isNull);
      expect(zeroed.resumePositionSeconds, isNull);
    });

    test('ResolvedStreamData deduplicates and sorts chapters and round-trips streams/tracks', () {
      const stream = VideoStreamOption(height: 1080, formatId: '137', url: 'https://s/137');
      const track = AudioTrackOption(
        formatId: '140-en',
        language: 'en-US',
        label: 'English',
        url: 'https://a/140',
        isOriginal: true,
      );
      expect(track.displayLabel, 'English (Original)');
      expect(track.shortCode, 'EN');

      const resolved = ResolvedStreamData(
        youtubeId: 'yt1',
        isLive: false,
        durationSeconds: 300,
        title: 'Title',
        channel: 'Chan',
        channelId: 'UC1',
        description: 'Desc',
        uploadDate: '20261201',
        videoStreams: [stream],
        audioUrl: 'https://a/140',
        audioTracks: [track],
        chapters: [
          VideoChapter(title: 'Second', startSeconds: 60),
          VideoChapter(title: 'Intro', startSeconds: 0, endSeconds: 60),
          VideoChapter(title: 'Dup', startSeconds: 60),
          VideoChapter(title: 'Bad', startSeconds: -5),
        ],
      );
      final parsed = ResolvedStreamData.fromJson(resolved.toJson());
      expect(parsed.videoStreams.single.formatId, '137');
      expect(parsed.audioTracks.single.formatId, '140-en');
      expect(parsed.chapters.map((c) => c.title).toList(), ['Intro', 'Second']);
      expect(VideoChapter.activeIndexAt(parsed.chapters, const Duration(seconds: 75)), 1);
      expect(VideoChapter.activeIndexAt(const [], Duration.zero), -1);
    });

    test('WatchedChannelSummary and SearchChannel normalize avatars and counts', () {
      final channel = WatchedChannelSummary.fromJson({
        'channelId': 'UC_A',
        'name': 'Alpha',
        'avatarUrl': '//yt3.ggpht.com/a.jpg',
        'isSubscribed': true,
        'watchCount': 4,
        'lastWatchedAt': '2026-12-01T10:00:00.000Z',
        'hasNewVideos': true,
        'newVideoCount': 2,
        'latestUploadAt': '2026-12-02T10:00:00.000Z',
        'isPinned': true,
      });
      expect(channel.avatarUrl, 'https://yt3.ggpht.com/a.jpg');
      expect(channel.stableKey, 'UC_A');
      expect(WatchedChannelSummary.fromJson(channel.toJson()).isPinned, isTrue);

      final searchChannel = SearchChannel.fromJson({
        'channelId': 'UC_S',
        'name': 'Search Chan',
        'avatarUrl': '//yt3.ggpht.com/s.jpg',
        'handle': '@search',
        'subscriberCount': 12500,
      });
      expect(searchChannel.avatarUrl, 'https://yt3.ggpht.com/s.jpg');
      expect(searchChannel.formattedSubscriberCount, '12.5K subscribers');
      expect(SearchChannel.fromJson(searchChannel.toJson()).handle, '@search');
    });

    test('ChannelVideosData and playlist DTOs round-trip JSON', () {
      const chVideos = ChannelVideosData(
        channelId: 'UC_A',
        channelName: 'Alpha',
        avatarUrl: '',
        videos: [],
      );
      expect(ChannelVideosData.fromJson(chVideos.toJson()).channelName, 'Alpha');

      const pl = PlaylistSummary(id: 'PL1', title: 'Mix', videoCountText: '3 videos');
      expect(PlaylistSummary.fromJson(pl.toJson()).id, 'PL1');

      const plVideos = PlaylistVideosData(playlistId: 'PL1', title: 'Mix', videos: []);
      expect(PlaylistVideosData.fromJson(plVideos.toJson()).playlistId, 'PL1');
    });

    test('interaction DTOs and enums round-trip cleanly', () {
      expect(VideoFeedbackAction.notInterested.apiValue, 'not_interested');
      expect(VideoLikeStatus.fromApi('LIKE'), VideoLikeStatus.like);
      expect(VideoLikeStatus.fromApi('dislike'), VideoLikeStatus.dislike);
      expect(VideoLikeStatus.fromApi('invalid'), VideoLikeStatus.none);

      const like = VideoLikeInfo(
        videoId: 'v1',
        status: VideoLikeStatus.like,
        likeCountText: '100',
        likedCountText: '101',
        authenticated: true,
      );
      expect(like.displayLikeCount, '101');
      final parsedLike = VideoLikeInfo.fromJson(like.toJson());
      expect(parsedLike.status, VideoLikeStatus.like);
      expect(parsedLike.authenticated, isTrue);

      const sub = ChannelSubscriptionInfo(channelId: 'UC1', subscribed: true, authenticated: true);
      final parsedSub = ChannelSubscriptionInfo.fromJson(sub.toJson());
      expect(parsedSub.subscribed, isTrue);
      expect(parsedSub.copyWith(subscribed: false).subscribed, isFalse);
    });

    test('interaction enums expose canonical apiValues sets', () {
      expect(VideoFeedbackAction.apiValues, {'not_interested', 'dont_recommend_channel'});
      expect(VideoLikeStatus.apiValues, {'none', 'like', 'dislike'});
    });
  });
}
